// SGMixBuild.h says what this does.
#include "SGMixBuild.h"
#include "SGMixEngine.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { kHop = 220 };                         // the onsets' step, 5 ms
static const double kSlowest = 80, kFastest = 160;   // tempos are read within one octave: half or double is the same beat
static const double kPriorWidth = 0.04;      // how far from Spotify's tempo the sound's own is looked for
static const double kBeatSure = 4;           // the onsets on the beats over the average one, for a beat to count as there
static const double kStretchMost = 0.08;     // beyond this a changed tempo is heard
static const double kBoundaryOff = 0.3;      // how far off the boundary given may be, in seconds
static const double kPlainSeconds = 5, kShortest = 1.5;
static const double kBassHz = 200;

static float monoAt(const SGMixAsk *a, uint64_t frame) {
    uint32_t i = frame & (SGMixRing - 1);
    return 0.5f * (a->left[i] + a->right[i]);
}

// ---- beats

typedef struct { double period, first, sure; } Beats;   // frames; `first` is a stream frame relative to the region's start

// How much louder each step got than the one before, in the bass and above it.
static float *onsets(const SGMixAsk *a, uint64_t from, uint32_t count) {
    float *out = calloc(count + 2, sizeof(float));
    if (!out) return NULL;
    enum { window = 4 };   // 20 ms, so a held bass note's own waves are not beats
    float low = 0, pole = 1 - expf(-2 * (float)M_PI * 150 / SGMixRate), before[2] = {0, 0}, recent[2][window] = {{0}};
    for (uint32_t h = 0; h < count; h++) {
        float energy[2] = {0, 0};
        for (uint32_t i = 0; i < kHop; i++) {
            float x = monoAt(a, from + (uint64_t)h * kHop + i);
            low += pole * (x - low);
            energy[0] += low * low / kHop;
            energy[1] += (x - low) * (x - low) / kHop;
        }
        for (int b = 0; b < 2; b++) {
            recent[b][h % window] = energy[b];
            float sum = 0;
            for (int i = 0; i < window; i++) sum += recent[b][i] / window;
            // Compressed, so a loud hit and a quieter one both count.
            float level = logf(1 + 1000 * sum);
            if (h) out[h] += fmaxf(0, level - before[b]);
            before[b] = level;
        }
    }
    return out;
}

// The onsets' average on a grid, over the average of all of them.
static double onGrid(const float *onset, uint32_t count, double average, double period, double first) {
    double sum = 0;
    uint32_t beats = 0;
    for (double at = first; at < count - 2; at += period, beats++) {
        uint32_t i = (uint32_t)at;
        double part = at - i;
        sum += onset[i] * (1 - part) + onset[i + 1] * part + 0.5 * (i ? onset[i - 1] : 0) * (1 - part) + 0.5 * onset[i + 2] * part;
    }
    return beats && average > 0 ? sum / beats / average : 0;
}

static double folded(double tempo) {
    if (!(tempo > 20 && tempo < 400)) return 0;
    while (tempo < kSlowest) tempo *= 2;
    while (tempo >= kFastest) tempo /= 2;
    return tempo;
}

static Beats findBeats(const SGMixAsk *a, uint64_t from, uint64_t to, double prior) {
    Beats best = {0};
    if (to < from + 4 * SGMixRate) return best;
    uint32_t count = (uint32_t)((to - from) / kHop);
    float *onset = onsets(a, from, count);
    if (!onset) return best;
    double average = 0;
    for (uint32_t i = 0; i < count; i++) average += onset[i] / count;
    prior = folded(prior);
    double slow = prior ? prior * (1 - kPriorWidth) : kSlowest, fast = prior ? prior * (1 + kPriorWidth) : kFastest;
    double hops = 60.0 * SGMixRate / kHop;
    // Fine enough that a grid stays within half a step of the beat to the region's end.
    for (double period = hops / fast; period <= hops / slow; period += 0.5 * period / count) {
        for (double first = 0; first < period; first += 1) {
            double sure = onGrid(onset, count, average, period, first);
            if (sure > best.sure) best = (Beats){period, first, sure};
        }
    }
    // The last hundredths of a step, by hill climbing.
    for (double by = 0.5; best.sure > 0 && by > 0.02; by /= 2) {
        for (int again = 0, moved = 1; moved && again < 20; again++) {
            moved = 0;
            Beats tries[] = {{best.period, best.first + by, 0}, {best.period, best.first - by, 0},
                             {best.period + by * best.period / count, best.first, 0}, {best.period - by * best.period / count, best.first, 0}};
            for (int i = 0; i < 4; i++) {
                if (tries[i].first < 0) continue;
                tries[i].sure = onGrid(onset, count, average, tries[i].period, tries[i].first);
                if (tries[i].sure > best.sure) best = tries[i], moved = 1;
            }
        }
    }
    free(onset);
    best.period *= kHop;
    best.first *= kHop;
    return best;
}

// Which of the four beats a bar starts on: the one Spotify's bar falls on, else the one with the most bass.
static int downbeat(const SGMixAsk *a, Beats beats, uint64_t from, uint64_t to, uint64_t bar) {
    if (bar) {
        double at = ((double)bar - (double)from - beats.first) / beats.period;
        long beat = lround(at);
        return (int)(((beat % 4) + 4) % 4);
    }
    double bass[4] = {0};
    float pole = 1 - expf(-2 * (float)M_PI * 120 / SGMixRate);
    for (int beat = 0;; beat++) {
        uint64_t at = from + (uint64_t)(beats.first + beat * beats.period), length = (uint64_t)(beats.period / 3);
        if (at + length > to) break;
        float low = 0;
        for (uint64_t i = 0; i < length; i++) {
            low += pole * (monoAt(a, at + i) - low);
            bass[beat % 4] += low * low;
        }
    }
    int most = 0;
    for (int i = 1; i < 4; i++) if (bass[i] > bass[most] * 1.05) most = i;
    return most;
}

// ---- where the songs really end and start

// Blocks of 50 ms.
static double loudness(const SGMixAsk *a, uint64_t at) {
    enum { block = SGMixRate / 20 };
    double sum = 0;
    for (uint32_t i = 0; i < block; i++) {
        float x = monoAt(a, at + i);
        sum += x * x;
    }
    return sqrt(sum / block);
}

static uint64_t lastSound(const SGMixAsk *a, uint64_t from, uint64_t to) {
    enum { block = SGMixRate / 20 };
    double most = 0;
    for (uint64_t at = from; at + block <= to; at += block) most = fmax(most, loudness(a, at));
    for (uint64_t at = to; at >= from + block; at -= block) if (loudness(a, at - block) > most * 0.06) return at;
    return from;
}

static uint64_t firstSound(const SGMixAsk *a, uint64_t from, uint64_t to) {
    enum { block = SGMixRate / 20 };
    double most = 0;
    for (uint64_t at = from; at + block <= to; at += block) most = fmax(most, loudness(a, at));
    for (uint64_t at = from; at + block <= to; at += block) if (loudness(a, at) > most * 0.02) return at;
    return from;
}

// The quietest 20 ms near where the songs should meet: a report of Spotify's says only roughly where.
static uint64_t quietest(const SGMixAsk *a) {
    enum { block = SGMixRate / 50 };
    uint64_t reach = (uint64_t)(kBoundaryOff * SGMixRate), best = a->boundary;
    double least = INFINITY;
    for (uint64_t at = a->boundary - reach; at + block <= a->boundary + reach; at += block) {
        double sum = 0;
        for (uint32_t i = 0; i < block; i++) sum += fabsf(monoAt(a, at + i));
        if (sum < least) least = sum, best = at + block / 2;
    }
    return best;
}

// ---- the last song at the next one's tempo

// Waveform similarity overlap-add: each piece is taken from within 10 ms of where the tempo puts it, where it runs on
// best from the piece before, so the pitch stays. At a speed of 1 it is a copy.
// shortcut: a drum hit may land up to 10 ms off or be softened, fine to kStretchMost; a phase vocoder to go beyond it.
static void stretch(const float *ring, uint64_t from, double speed, float *out, uint32_t frames, const int32_t *offsets) {
    enum { piece = 1024 };
    uint64_t taken = from;
    for (uint32_t k = 0; k * piece < frames; k++) {
        uint64_t next = from + (uint64_t)llround((double)k * piece * speed) + offsets[k];
        uint32_t count = frames - k * piece < piece ? frames - k * piece : piece;
        for (uint32_t i = 0; i < count; i++) {
            float old = ring[(taken + i) & (SGMixRing - 1)], fresh = ring[(next + i) & (SGMixRing - 1)];
            float part = k ? (float)i / piece : 1;
            out[k * piece + i] = old + (fresh - old) * part;
        }
        taken = next + piece;
    }
}

static int32_t *stretchOffsets(const SGMixAsk *a, uint64_t from, double speed, uint32_t frames) {
    enum { piece = 1024, reach = 441 };
    uint32_t pieces = frames / piece + 1;
    int32_t *offsets = calloc(pieces, sizeof(int32_t));
    if (!offsets) return NULL;
    uint64_t taken = from + piece;
    for (uint32_t k = 1; k < pieces; k++) {
        uint64_t ideal = from + (uint64_t)llround((double)k * piece * speed);
        double best = -INFINITY;
        int32_t at = 0;
        // Every fourth offset by every fourth sample, then each one around the best.
        for (int pass = 0; pass < 2; pass++) {
            int32_t low = pass ? at - 4 : -reach, high = pass ? at + 4 : reach, by = pass ? 1 : 4;
            if (pass) best = -INFINITY;
            for (int32_t d = low; d <= high; d += by) {
                double product = 0, power = 1e-9;
                for (uint32_t i = 0; i < piece; i += pass ? 1 : 4) {
                    float x = monoAt(a, taken + i), y = monoAt(a, ideal + d + i);
                    product += x * y;
                    power += y * y;
                }
                // Of two that run on as well, the one nearer the beat.
                double score = product / sqrt(power);
                score -= fabs(score) * 0.1 * abs(d) / reach;
                if (score > best) best = score, at = d;
            }
        }
        offsets[k] = speed == 1 ? 0 : at;
        taken = ideal + offsets[k] + piece;
    }
    return offsets;
}

// ---- the blend

static void blend(const float *old, const float *ring, uint64_t in, float *out, uint32_t frames, double bassFrames) {
    float pole = 1 - expf(-2 * (float)M_PI * (float)kBassHz / SGMixRate), low[2][2] = {{0}};
    for (uint32_t i = 0; i < frames; i++) {
        float source[2] = {old[i], ring[(in + i) & (SGMixRing - 1)]}, bass[2];
        for (int s = 0; s < 2; s++) {
            low[s][0] += pole * (source[s] - low[s][0]);
            low[s][1] += pole * (low[s][0] - low[s][1]);
            bass[s] = low[s][1];
        }
        // Equal power above the bass over the whole mix; the bass changes hands around the middle.
        float t = (float)(i + 1) / frames, turn = t * (float)M_PI_2;
        float b = (float)((i + 1 - frames / 2.0) / bassFrames + 0.5);
        b = fminf(1, fmaxf(0, b)) * (float)M_PI_2;
        float x = (source[0] - bass[0]) * cosf(turn) + (source[1] - bass[1]) * sinf(turn) + bass[0] * cosf(b) + bass[1] * sinf(b);
        float size = fabsf(x);
        out[i] = size > 0.95f ? copysignf(0.95f + 0.05f * tanhf((size - 0.95f) / 0.05f), x) : x;
    }
}

bool SGMixBuild(const SGMixAsk *a, float *left, float *right, SGMixMade *made) {
    *made = (SGMixMade){.speed = 1};
    if (a->boundary < a->earliest + 2 * SGMixRate || a->end < a->boundary + 2 * SGMixRate || a->end - a->earliest > SGMixRing) return false;
    uint64_t boundary = quietest(a), entry = boundary + a->entry;
    made->boundary = boundary;
    if (a->end < entry + 2 * SGMixRate) return false;
    uint64_t lastOut = lastSound(a, a->earliest, boundary), firstIn = firstSound(a, entry, a->end);
    if (firstIn + 2 * SGMixRate > a->end || loudness(a, firstIn) < 1e-5) return false;

    Beats out = findBeats(a, a->earliest, lastOut, a->tempoOut), in = findBeats(a, firstIn, a->end, a->tempoIn);
    // Spotify's tempo can be wrong for a song: then the sound alone says.
    if (a->tempoOut && out.sure < kBeatSure) out = findBeats(a, a->earliest, lastOut, 0);
    if (a->tempoIn && in.sure < kBeatSure) in = findBeats(a, firstIn, a->end, 0);
    bool outBeat = out.sure >= kBeatSure, inBeat = in.sure >= kBeatSure;
    if (outBeat) made->tempoOut = 60.0 * SGMixRate / out.period;
    if (inBeat) made->tempoIn = 60.0 * SGMixRate / in.period;
    if (outBeat && inBeat) {
        double speed = out.period / in.period;
        if (speed > M_SQRT2) speed /= 2;
        if (speed < M_SQRT1_2) speed *= 2;
        if (fabs(speed - 1) <= kStretchMost) {
            // Tempos this close are one tempo: the grid's own error is no smaller.
            if (fabs(speed - 1) < 0.0005) speed = 1;
            double barIn = 4 * in.period, barOut = 4 * out.period;
            double startIn = firstIn + in.first + downbeat(a, in, firstIn, a->end, a->barIn) * in.period;
            // A bar that starts just before the first beat heard is that bar, not the next.
            while (startIn - barIn >= firstIn - 0.1 * in.period) startIn -= barIn;
            double startOut = a->earliest + out.first + downbeat(a, out, a->earliest, lastOut, a->barOut) * out.period;
            while (startOut - barOut >= a->earliest) startOut -= barOut;
            for (int bars = (int)fmax(1, round(a->seconds * SGMixRate / barIn)); bars >= 1; bars--) {
                double frames = bars * barIn;
                if (frames > SGMixLongest || startIn + frames > a->end) continue;
                double latest = lastOut + 0.25 * SGMixRate - frames * speed;
                if (latest < startOut) continue;
                double wish = fmin(a->exit, latest), at = startOut + round((wish - startOut) / barOut) * barOut;
                if (at < startOut) at = startOut;
                if (at > latest) at -= barOut;
                if (at < startOut) continue;
                made->out = (uint64_t)llround(at);
                made->in = (uint64_t)llround(startIn);
                made->frames = (uint32_t)frames;
                made->speed = speed;
                made->matched = true;
                break;
            }
        }
    }
    if (!made->frames) {
        double room = fmin((double)(lastOut - a->earliest), (double)(a->end - firstIn)) / SGMixRate;
        double seconds = fmin(fmin(a->seconds, kPlainSeconds), room);
        if (seconds < kShortest) return false;
        made->frames = (uint32_t)(seconds * SGMixRate);
        uint64_t latest = lastOut - made->frames;
        // Shorter than asked for, so later: no more of the song is given up than the blend needs.
        made->out = a->windsDown && a->windsDown < latest ? a->windsDown : latest;
        if (made->out < a->earliest) made->out = a->earliest;
        made->in = firstIn;
    }

    int32_t *offsets = stretchOffsets(a, made->out, made->speed, made->frames);
    float *old = malloc(made->frames * sizeof(float));
    bool ok = offsets && old;
    double bass = made->matched ? 2 * in.period : 0.5 * SGMixRate;
    for (int c = 0; ok && c < 2; c++) {
        const float *ring = c ? a->right : a->left;
        stretch(ring, made->out, made->speed, old, made->frames, offsets);
        blend(old, ring, made->in, c ? right : left, made->frames, bass);
    }
    free(offsets);
    free(old);
    return ok;
}
