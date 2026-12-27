// SGMixEngine.h says what this does.
#include "SGMixEngine.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum {
    kTrickle = 8,      // waiting for the mix, a share of what plays, so Spotify's decoder never sits idle
    kDrain = 2,        // letting the lead go
    kPull = 512,       // at once, no more than Spotify's mixer makes in one go: what is missing ends with one
    kNothing = 8,      // zeros in a row, on both sides, that no sound of a song's has
    kSpare = SGMixRate,
    kHistory = 8192,
};
enum { none, armed, mixing };

static float *ringLeft, *ringRight, *mixLeft, *mixRight;
static atomic_bool made;
static _Atomic uint64_t readFrame, heardFrame, played;
static _Atomic uint64_t target, kept, unsure, resumed, missed;
static uint64_t blank;   // zeros played since the last sound, for want of anything else
static _Atomic double pace, fastest;
static atomic_uint size;   // of a render, in frames
static atomic_bool flushAsked, zerosGo;
static atomic_uint generation;
static atomic_int phase;
static uint64_t mixOut, mixIn;   // written while none, read once armed
static uint32_t mixFrames, mixAt;
static _Atomic double renderedAt;

// The past, for a report made a while ago: what was read and what was played, noted where reading stops keeping even
// time, so between two notes both ran evenly. The render's thread writes, any reads.
static struct { _Atomic double at; _Atomic uint64_t read, played; } history[kHistory];
static _Atomic uint32_t historyCount;
static struct { double at; uint64_t read, played; } last;   // the render before, noted or not

bool SGMixMake(void) {
    if (atomic_load(&made)) return true;
    size_t ring = SGMixRing * sizeof(float), mix = SGMixLongest * sizeof(float);
    ringLeft = calloc(1, ring), ringRight = calloc(1, ring), mixLeft = calloc(1, mix), mixRight = calloc(1, mix);
    if (!ringLeft || !ringRight || !mixLeft || !mixRight) {
        free(ringLeft), free(ringRight), free(mixLeft), free(mixRight);
        return false;
    }
    atomic_store(&made, true);
    return true;
}

static void clearPlan(void) {
    atomic_store(&target, 0);
    atomic_store(&phase, none);
}

// The zeros `count` frames start with, or end with.
static uint32_t nothing(const float *left, const float *right, uint32_t count, bool atEnd) {
    uint32_t n = 0;
    while (n < count) {
        uint32_t i = atEnd ? count - 1 - n : n;
        if (left[i] != 0 || right[i] != 0) break;
        n++;
    }
    return n;
}

// Up to `count` frames into the ring, or until Spotify has no more for now. In a silence there is no telling that, so
// of one no more than `playing`, what plays meanwhile, which it always has.
static void fill(uint64_t count, uint32_t playing, SGMixPull pull, void *context, int32_t *status) {
    for (uint64_t done = 0; count;) {
        uint64_t read = atomic_load(&readFrame), zeros = atomic_load(&unsure);
        uint32_t at = (read + zeros) & (SGMixRing - 1), run = SGMixRing - at, got = 0;
        if (run > kPull) run = kPull;
        if (run > count) run = (uint32_t)count;
        float *left = ringLeft + at, *right = ringRight + at;
        *status = pull(context, run, left, right, &got);
        if (*status) return;
        uint32_t head = nothing(left, right, got, false), tail = nothing(left, right, got, true);
        if (head < got && zeros + blank) {
            if (head >= kNothing) read += zeros;   // the silence runs on into this: the song's own
            else {
                // Sound at once: the zeros before it were sound missing, and it goes in the place of those not played.
                for (uint32_t i = 0; i < got; i++) {
                    uint32_t to = (read + i) & (SGMixRing - 1);
                    ringLeft[to] = left[i], ringRight[to] = right[i];
                }
                uint64_t unset = 0;
                if (zeros + blank >= kNothing) atomic_compare_exchange_strong(&resumed, &unset, read);
                atomic_fetch_add(&missed, blank);
            }
            zeros = blank = 0;
        }
        atomic_store(&unsure, zeros + tail);
        atomic_store_explicit(&readFrame, read + got - tail, memory_order_release);
        count -= run, done += run;
        if (got < run || (tail && done >= playing)) return;
    }
}

static void copy(float *left, float *right, uint64_t frame, uint32_t count) {
    uint32_t at = frame & (SGMixRing - 1), first = SGMixRing - at < count ? SGMixRing - at : count;
    memcpy(left, ringLeft + at, first * sizeof(float));
    memcpy(right, ringRight + at, first * sizeof(float));
    memcpy(left + first, ringLeft, (count - first) * sizeof(float));
    memcpy(right + first, ringRight, (count - first) * sizeof(float));
}

static uint64_t least(uint64_t a, uint64_t b) { return a < b ? a : b; }

static uint64_t toRead(uint32_t frames, uint64_t heard, uint64_t read, int now) {
    uint64_t held = read - heard, ahead = held + atomic_load(&unsure), to = atomic_load(&target), rest = atomic_load(&kept), want;
    if (to > heard + ahead) want = least(to - heard - ahead, (uint64_t)(frames * atomic_load(&pace)));
    else if (to || now != none) want = frames / kTrickle;
    else if (ahead >= rest + frames) want = frames / kDrain;
    else want = least(rest + frames - ahead, frames * (uint64_t)SGMixFastest);
    // The mix jumps over what lies between, so it needs nothing more of the stream.
    bool jumps = now == mixing || (now == armed && mixOut >= heard && mixOut - heard < frames);
    if (!jumps && held + want < frames) want = frames - held;
    return least(want, SGMixRing - kSpare > ahead ? SGMixRing - kSpare - ahead : 0);
}

// What Spotify has ready is so many frames, so how fast it can be read goes by how many are played at once: four times
// as many with the screen off as with it on, say.
static void timeReading(uint32_t frames, uint64_t want, uint64_t got) {
    static double given, taken;
    uint32_t were = atomic_load(&size);
    if (frames > were * 1.5 || frames < were / 1.5) {
        given = taken = 0;
        atomic_store(&size, frames);
        atomic_store(&fastest, 0);
    }
    // Given all of less, there may be more; nothing at all is a silence, or the network.
    if (!got || (got >= want && want < frames * SGMixFastest)) return;
    given += got, taken += frames;
    if (taken < SGMixRate) return;
    atomic_store(&fastest, given / taken);
    given /= 2, taken /= 2;
}

static void note(double at, uint64_t read, uint64_t total) {
    uint32_t entry = atomic_load(&historyCount);
    atomic_store(&history[entry % kHistory].at, at);
    atomic_store(&history[entry % kHistory].read, read);
    atomic_store(&history[entry % kHistory].played, total);
    atomic_store(&historyCount, entry + 1);
}

static void remember(double now, uint64_t read, uint64_t total) {
    static double at;   // the last note's
    static uint64_t noted;
    double off = (double)(read - noted) - (now - at) * SGMixRate;
    if (!atomic_load(&historyCount) || fabs(off) > 0.05 * SGMixRate || now - last.at > 0.25) {
        if (last.at > at) note(last.at, last.read, last.played);
        note(now, read, total);
        at = now;
        noted = read;
    }
    last.at = now, last.read = read, last.played = total;
}

int32_t SGMixRender(uint32_t frames, float *left, float *right, uint32_t *got, SGMixPull pull, void *context, double now) {
    if (!atomic_load(&made)) return pull(context, frames, left, right, got);
    if (atomic_exchange(&flushAsked, false)) {
        // Only the mix: what is to be read ahead may have been asked for since the flush.
        atomic_store(&phase, none);
        atomic_store(&heardFrame, atomic_load(&readFrame));
        atomic_store(&unsure, 0);
        blank = 0;
    }
    if (atomic_exchange(&zerosGo, false)) atomic_store(&unsure, 0);
    uint64_t heard = atomic_load(&heardFrame), want = 0, given = 0;
    int32_t status = 0;
    uint32_t done = 0;
    int state = atomic_load_explicit(&phase, memory_order_acquire);
    if (heard == atomic_load(&readFrame) && !atomic_load(&unsure) && !atomic_load(&target) && !atomic_load(&kept) && state == none) {
        // Nothing held and nothing to hold: Spotify's sound straight through.
        status = pull(context, frames, left, right, got ? &done : NULL);
        if (!got) done = frames;
        if (status) done = 0;
        atomic_fetch_add(&readFrame, done);
        heard += done;
    } else {
        uint64_t read = atomic_load(&readFrame);
        want = toRead(frames, heard, read, state);
        fill(want, frames, pull, context, &status);
        given = atomic_load(&readFrame) - read;
        read += given;
        while (done < frames) {
            uint32_t run = frames - done;
            if (state == armed) {
                if (heard > mixOut) {   // too late for it
                    clearPlan();
                    state = none;
                } else if (heard == mixOut) {
                    // Stood down on the main thread at this moment, it is not started.
                    int was = armed;
                    if (atomic_compare_exchange_strong(&phase, &was, mixing)) {
                        state = mixing;
                        mixAt = 0;
                        heard = mixIn;
                    } else state = none;
                } else if (mixOut - heard < run) run = (uint32_t)(mixOut - heard);
            }
            if (state == mixing) {
                if (mixFrames - mixAt < run) run = mixFrames - mixAt;
                memcpy(left + done, mixLeft + mixAt, run * sizeof(float));
                memcpy(right + done, mixRight + mixAt, run * sizeof(float));
                mixAt += run;
                if (mixAt == mixFrames) {
                    clearPlan();
                    state = none;
                }
            } else {
                uint64_t held = read - heard, zeros = atomic_load(&unsure);
                if (held < run && zeros) {
                    // Nothing came after them, so they play, as silence.
                    uint64_t taken = least(zeros, run - held);
                    read += taken, held += taken, blank += taken;
                    atomic_store(&readFrame, read);
                    atomic_store(&unsure, zeros - taken);
                }
                if (held < run) run = (uint32_t)held;
                if (!run) break;
                copy(left + done, right + done, heard, run);
            }
            heard += run;
            done += run;
        }
        if (done) status = 0;
    }
    memset(left + done, 0, (frames - done) * sizeof(float));
    memset(right + done, 0, (frames - done) * sizeof(float));
    if (got) *got = done;
    atomic_store(&heardFrame, heard);
    uint64_t total = atomic_load(&played) + done;
    atomic_store(&played, total);
    remember(now, atomic_load(&readFrame), total);
    timeReading(frames, want, given);
    atomic_store(&renderedAt, now);
    return status;
}

void SGMixReadAhead(uint64_t to, double times) {
    atomic_store(&pace, times);
    atomic_store(&target, to);
}

void SGMixKeep(uint64_t frames) { atomic_store(&kept, frames); }
void SGMixLetGo(void) { atomic_store(&zerosGo, true); }

void SGMixAwait(void) {
    atomic_store(&resumed, 0);
    SGMixLetGo();
}

void SGMixStandDown(void) {
    atomic_store(&target, 0);
    int was = armed;   // one already playing is played to its end
    atomic_compare_exchange_strong(&phase, &was, none);
}

void SGMixFlush(void) {
    atomic_fetch_add(&generation, 1);
    atomic_store(&target, 0);
    atomic_store(&kept, 0);
    atomic_store(&flushAsked, true);
}

SGMixStatus SGMixRead(void) {
    int state = atomic_load(&phase);
    uint64_t heard = atomic_load(&heardFrame), read = atomic_load(&readFrame);
    return (SGMixStatus){atomic_load(&flushAsked) ? read : heard, read, atomic_load(&unsure), atomic_load(&resumed), atomic_load(&missed), atomic_load(&generation),
                         state == armed, state == mixing, atomic_load(&renderedAt), atomic_load(&size), atomic_load(&fastest)};
}

// The two notes `at` lies between: what was read and played by the one and by the other.
typedef struct { double from, to, read, readTo, played, playedTo; } Between;
static bool around(double at, Between *b) {
    uint32_t count = atomic_load(&historyCount);
    if (!count) return false;
    // The render may be writing the oldest ones again: only the newer half is read.
    uint32_t known = count < kHistory / 2 ? count : kHistory / 2, entry = count - 1;
    for (uint32_t back = 1; back < known && atomic_load(&history[entry % kHistory].at) > at; back++) entry--;
    bool newest = entry + 1 == count;
    uint32_t i = entry % kHistory, next = (entry + 1) % kHistory;
    *b = (Between){atomic_load(&history[i].at), newest ? atomic_load(&renderedAt) : atomic_load(&history[next].at),
                   (double)atomic_load(&history[i].read), (double)(newest ? atomic_load(&readFrame) : atomic_load(&history[next].read)),
                   (double)atomic_load(&history[i].played), (double)(newest ? atomic_load(&played) : atomic_load(&history[next].played))};
    return true;
}

static double partOf(const Between *b, double at) { return b->to > b->from ? fmin(1, fmax(0, (at - b->from) / (b->to - b->from))) : 0; }
static bool stood(const Between *b) { return b->playedTo - b->played < (b->to - b->from) * SGMixRate / 2; }   // a pause

double SGMixLeadAt(double at) {
    Between b;
    if (!around(at, &b)) return 0;
    // Read less played then is the clock's lead; what was jumped over since brings what is heard closer.
    double part = stood(&b) ? 0 : partOf(&b, at);
    return (b.read - b.played + (b.readTo - b.read - b.playedTo + b.played) * part - SGMixJumped()) / SGMixRate;
}

double SGMixReadAt(double *at) {
    Between b;
    if (!around(*at, &b)) return 0;
    *at = fmax(*at, b.from);
    return b.read + (stood(&b) ? 0 : (b.readTo - b.read) * partOf(&b, *at));
}

double SGMixJumped(void) {
    return (double)(int64_t)(SGMixRead().heard - atomic_load(&played));
}

double SGMixHeardAt(double *at, double jumped) {
    Between b;
    if (!around(*at, &b)) return jumped;
    *at = fmax(*at, stood(&b) ? b.to : b.from);
    return b.played + (b.playedTo - b.played) * partOf(&b, *at) + jumped;
}

const float *SGMixRingLeft(void) { return ringLeft; }
const float *SGMixRingRight(void) { return ringRight; }
float *SGMixBufferLeft(void) { return mixLeft; }
float *SGMixBufferRight(void) { return mixRight; }

bool SGMixArm(uint64_t out, uint64_t in, uint32_t frames, uint32_t made) {
    if (atomic_load(&phase) != none || !frames || frames > SGMixLongest || made != atomic_load(&generation)) return false;
    if (atomic_load(&heardFrame) >= out || in <= out || atomic_load(&readFrame) < in + frames) return false;
    mixOut = out, mixIn = in, mixFrames = frames;
    atomic_store_explicit(&phase, armed, memory_order_release);
    return true;
}
