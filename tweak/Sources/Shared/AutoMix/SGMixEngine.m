// SGMixEngine.h says what this does.
#include "SGMixEngine.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum {
    kBurst = 6,        // reading ahead, times what plays
    kTrickle = 8,      // waiting for the mix, a share of what plays, so Spotify's decoder never sits idle
    kDrain = 2,        // letting the lead go
    kSpare = SGMixRate,
    kHistory = 8192,
};
enum { none, armed, mixing };

static float *ringLeft, *ringRight, *mixLeft, *mixRight;
static atomic_bool made;
static _Atomic uint64_t readFrame, heardFrame, played;
static _Atomic uint64_t gateAt[2], gateTo[2];
static atomic_bool flushAsked;
static atomic_uint generation;
static atomic_int phase;
static uint64_t mixOut, mixIn;   // written while none, read once armed
static uint32_t mixFrames, mixAt;
static _Atomic double renderedAt;
static atomic_uint renderFrames;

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
    for (int i = 0; i < 2; i++) atomic_store(&gateTo[i], 0);
    atomic_store(&phase, none);
}

// Up to `count` frames into the ring; false once Spotify has no more for now.
static bool fill(uint64_t count, SGMixPull pull, void *context, int32_t *status) {
    while (count) {
        uint64_t frame = atomic_load_explicit(&readFrame, memory_order_relaxed);
        uint32_t at = frame & (SGMixRing - 1), run = SGMixRing - at, got = 0;
        if (run > count) run = (uint32_t)count;
        *status = pull(context, run, ringLeft + at, ringRight + at, &got);
        if (*status) return false;
        atomic_store_explicit(&readFrame, frame + got, memory_order_release);
        if (got < run) return false;
        count -= run;
    }
    return true;
}

static void copy(float *left, float *right, uint64_t frame, uint32_t count) {
    uint32_t at = frame & (SGMixRing - 1), first = SGMixRing - at < count ? SGMixRing - at : count;
    memcpy(left, ringLeft + at, first * sizeof(float));
    memcpy(right, ringRight + at, first * sizeof(float));
    memcpy(left + first, ringLeft, (count - first) * sizeof(float));
    memcpy(right + first, ringRight, (count - first) * sizeof(float));
}

static uint64_t toRead(uint32_t frames, uint64_t heard, uint64_t read, int now) {
    uint64_t held = read - heard, target = 0, want;
    bool waiting = now != none;
    for (int i = 0; i < 2; i++) {
        uint64_t to = atomic_load(&gateTo[i]);
        if (!to) continue;
        if (heard >= atomic_load(&gateAt[i])) {
            waiting = true;
            if (to > target) target = to;
        }
    }
    if (target > read) want = target - read < frames * (uint64_t)kBurst ? target - read : frames * (uint64_t)kBurst;
    else want = held < frames ? 0 : frames / (waiting ? kTrickle : kDrain);
    // The mix jumps over what lies between, so it needs nothing more of the stream.
    bool jumps = now == mixing || (now == armed && mixOut >= heard && mixOut - heard < frames);
    if (!jumps && held + want < frames) want = frames - held;
    uint64_t room = SGMixRing - kSpare > held ? SGMixRing - kSpare - held : 0;
    return want < room ? want : room;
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
    }
    uint64_t heard = atomic_load(&heardFrame);
    int32_t status = 0;
    uint32_t done = 0;
    bool waits = false;
    for (int i = 0; i < 2; i++) waits |= atomic_load(&gateTo[i]) && heard >= atomic_load(&gateAt[i]);
    int state = atomic_load_explicit(&phase, memory_order_acquire);
    if (heard == atomic_load(&readFrame) && !waits && state == none) {
        // Nothing held and nothing to hold: Spotify's sound straight through.
        status = pull(context, frames, left, right, &done);
        if (status) done = 0;
        atomic_fetch_add(&readFrame, done);
        heard += done;
    } else {
        fill(toRead(frames, heard, atomic_load(&readFrame), state), pull, context, &status);
        uint64_t read = atomic_load(&readFrame);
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
                uint64_t held = read - heard;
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
    atomic_store(&renderFrames, frames);
    atomic_store(&renderedAt, now);
    return status;
}

void SGMixReadAhead(int gate, uint64_t at, uint64_t to) {
    atomic_store(&gateTo[gate], 0);
    atomic_store(&gateAt[gate], at);
    atomic_store(&gateTo[gate], to);
}

void SGMixStandDown(void) {
    for (int i = 0; i < 2; i++) atomic_store(&gateTo[i], 0);
    int was = armed;   // one already playing is played to its end
    atomic_compare_exchange_strong(&phase, &was, none);
}

void SGMixFlush(void) {
    atomic_fetch_add(&generation, 1);
    for (int i = 0; i < 2; i++) atomic_store(&gateTo[i], 0);
    atomic_store(&flushAsked, true);
}

SGMixStatus SGMixRead(void) {
    int state = atomic_load(&phase);
    uint64_t heard = atomic_load(&heardFrame), read = atomic_load(&readFrame);
    return (SGMixStatus){atomic_load(&flushAsked) ? read : heard, read, atomic_load(&generation), state == armed, state == mixing, atomic_load(&renderedAt), atomic_load(&renderFrames) * kBurst};
}

// What was read and played by `at`.
static bool pastAt(double at, double *read, double *total) {
    uint32_t count = atomic_load(&historyCount);
    if (!count) return false;
    // The render may be writing the oldest ones again: only the newer half is read.
    uint32_t kept = count < kHistory / 2 ? count : kHistory / 2, entry = count - 1;
    for (uint32_t back = 1; back < kept && atomic_load(&history[entry % kHistory].at) > at; back++) entry--;
    double from = atomic_load(&history[entry % kHistory].at), to = entry + 1 < count ? atomic_load(&history[(entry + 1) % kHistory].at) : atomic_load(&renderedAt);
    uint64_t readTo = entry + 1 < count ? atomic_load(&history[(entry + 1) % kHistory].read) : atomic_load(&readFrame);
    uint64_t playedTo = entry + 1 < count ? atomic_load(&history[(entry + 1) % kHistory].played) : atomic_load(&played);
    double part = to > from ? fmin(1, fmax(0, (at - from) / (to - from))) : 0;
    *read = (double)atomic_load(&history[entry % kHistory].read), *total = (double)atomic_load(&history[entry % kHistory].played);
    *read += ((double)readTo - *read) * part;
    *total += ((double)playedTo - *total) * part;
    return true;
}

double SGMixLeadAt(double at) {
    double read, total;
    if (!pastAt(at, &read, &total)) return 0;
    // Read less played then is the clock's lead; what was jumped over since brings what is heard closer.
    int64_t jumped = (int64_t)(SGMixRead().heard - atomic_load(&played));
    return (read - total - (double)jumped) / SGMixRate;
}

double SGMixReadAt(double at) {
    double read, total;
    return pastAt(at, &read, &total) ? read : 0;
}

double SGMixJumped(void) {
    return (double)(int64_t)(SGMixRead().heard - atomic_load(&played));
}

double SGMixHeardAt(double *at, double jumped) {
    uint32_t count = atomic_load(&historyCount), kept = count < kHistory / 2 ? count : kHistory / 2;
    if (!count) return jumped;
    double oldest = atomic_load(&history[(count - kept) % kHistory].at), read, total;
    if (*at < oldest) *at = oldest;
    pastAt(*at, &read, &total);
    return total + jumped;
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
