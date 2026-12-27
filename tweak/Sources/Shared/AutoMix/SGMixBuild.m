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
static const double kStretchMost = 0.15;     // beyond this a changing tempo is heard; each song is halfway there at most while loud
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

// The last song's speed at the next one's tempo, 0 where that is too far off. Half or double is the same beat.
static double speedTo(double tempoOut, double tempoIn) {
    double speed = tempoIn / tempoOut;
    if (speed > M_SQRT2) speed /= 2;
    if (speed < M_SQRT1_2) speed *= 2;
    return fabs(log(speed)) <= log(1 + kStretchMost) ? speed : 0;
}

double SGMixLength(double tempoOut, double tempoIn, double seconds) {
    tempoOut = folded(tempoOut), tempoIn = folded(tempoIn);
    return !tempoOut || !tempoIn || speedTo(tempoOut, tempoIn) ? seconds : fmin(seconds, kPlainSeconds);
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

// ---- the songs moved to each other's tempo

// A song played from `from` on, or back from it (`by` -1), at its own speed there and `speed` at the mix's other end,
// changing evenly between.
typedef struct { uint64_t from; int by; double speed; uint32_t frames; } Glide;

// The frames of the song gone by after `at` of the mix's.
static double gone(Glide g, double at) { return at + (g.speed - 1) * at * at / (2 * g.frames); }
static uint32_t place(Glide g, int64_t frame) { return (uint32_t)(g.from + g.by * frame) & (SGMixRing - 1); }

enum { kPiece = 1024 };

// Waveform similarity overlap-add: each piece is taken from within 10 ms of where the tempo puts it, where it runs on
// best from the piece before, so the pitch stays. The first piece is a copy, so the song runs on into the mix, or out of it.
// shortcut: a drum hit may land up to 10 ms off or be softened, fine to kStretchMost; a phase vocoder to go beyond it.
static void stretch(const float *ring, Glide g, float *out, const int32_t *offsets) {
    int64_t taken = 0;
    for (uint32_t k = 0; k * kPiece < g.frames; k++) {
        int64_t next = llround(gone(g, k * (double)kPiece)) + offsets[k];
        uint32_t count = g.frames - k * kPiece < kPiece ? g.frames - k * kPiece : kPiece;
        for (uint32_t i = 0; i < count; i++) {
            float old = ring[place(g, taken + i)], fresh = ring[place(g, next + i)];
            uint32_t at = k * kPiece + i;
            out[g.by > 0 ? at : g.frames - 1 - at] = old + (fresh - old) * (k ? (float)i / kPiece : 1);
        }
        taken = next + kPiece;
    }
}

static int32_t *stretchOffsets(const SGMixAsk *a, Glide g) {
    enum { reach = 441 };
    uint32_t pieces = g.frames / kPiece + 1;
    int32_t *offsets = calloc(pieces, sizeof(int32_t));
    if (!offsets || g.speed == 1) return offsets;   // a copy
    int64_t taken = kPiece;
    for (uint32_t k = 1; k < pieces; k++) {
        int64_t ideal = llround(gone(g, k * (double)kPiece));
        double best = -INFINITY;
        int32_t at = 0;
        // Every fourth offset by every fourth sample, then each one around the best.
        for (int pass = 0; pass < 2; pass++) {
            int32_t low = pass ? at - 4 : -reach, high = pass ? at + 4 : reach, by = pass ? 1 : 4;
            if (pass) best = -INFINITY;
            for (int32_t d = low; d <= high; d += by) {
                double product = 0, power = 1e-9;
                for (uint32_t i = 0; i < kPiece; i += pass ? 1 : 4) {
                    uint32_t from = place(g, taken + i), to = place(g, ideal + d + i);
                    float x = 0.5f * (a->left[from] + a->right[from]), y = 0.5f * (a->left[to] + a->right[to]);
                    product += x * y;
                    power += y * y;
                }
                // Of two that run on as well, the one nearer the beat.
                double score = product / sqrt(power);
                score -= fabs(score) * 0.1 * abs(d) / reach;
                if (score > best) best = score, at = d;
            }
        }
        offsets[k] = at;
        taken = ideal + at + kPiece;
    }
    return offsets;
}

// ---- the blend

// Equal power above the bass over the whole mix, even at `turn`; the bass changes hands in the `bassFrames` up to it.
static void blend(const float *old, const float *new, float *out, uint32_t frames, double turn, double bassFrames) {
    float pole = 1 - expf(-2 * (float)M_PI * (float)kBassHz / SGMixRate), low[2][2] = {{0}};
    float bend = (float)(log(0.5) / log(turn / frames));
    for (uint32_t i = 0; i < frames; i++) {
        float source[2] = {old[i], new[i]}, bass[2];
        for (int s = 0; s < 2; s++) {
            low[s][0] += pole * (source[s] - low[s][0]);
            low[s][1] += pole * (low[s][0] - low[s][1]);
            bass[s] = low[s][1];
        }
        float t = powf((float)(i + 1) / frames, bend) * (float)M_PI_2;
        float b = (float)((i + 1 - turn) / bassFrames + 1);
        b = fminf(1, fmaxf(0, b)) * (float)M_PI_2;
        float x = (source[0] - bass[0]) * cosf(t) + (source[1] - bass[1]) * sinf(t) + bass[0] * cosf(b) + bass[1] * sinf(b);
        float size = fabsf(x);
        out[i] = size > 0.95f ? copysignf(0.95f + 0.05f * tanhf((size - 0.95f) / 0.05f), x) : x;
    }
}

// The one of `first`, `first` + `step`... nearest `near`, kept between `low` and `high`; -1 with none there.
static double nearest(double first, double step, double near, double low, double high) {
    double at = first + round((near - first) / step) * step;
    while (at > high) at -= step;
    while (at < low) at += step;
    return at <= high ? at : -1;
}

bool SGMixBuild(const SGMixAsk *a, float *left, float *right, SGMixMade *made) {
    *made = (SGMixMade){.speed = 1};
    if (a->last < a->earliest + 2 * SGMixRate || a->first < a->last || a->end < a->first + 2 * SGMixRate || a->end - a->earliest > SGMixRing) return false;
    uint64_t entry = a->first + a->entry;
    if (a->end < entry + 2 * SGMixRate) return false;
    uint64_t lastOut = lastSound(a, a->earliest, a->last), firstIn = firstSound(a, entry, a->end);
    if (firstIn + 2 * SGMixRate > a->end) firstIn = entry;   // all but silent: the last song fades out over it

    Beats out = findBeats(a, a->earliest, lastOut, a->tempoOut), in = findBeats(a, firstIn, a->end, a->tempoIn);
    // Spotify's tempo can be wrong for a song: then the sound alone says.
    if (a->tempoOut && out.sure < kBeatSure) out = findBeats(a, a->earliest, lastOut, 0);
    if (a->tempoIn && in.sure < kBeatSure) in = findBeats(a, firstIn, a->end, 0);
    bool outBeat = out.sure >= kBeatSure, inBeat = in.sure >= kBeatSure;
    double startOut = 0, startIn = 0, barOut = 4 * out.period, barIn = 4 * in.period;
    if (outBeat) {
        made->tempoOut = 60.0 * SGMixRate / out.period;
        startOut = a->earliest + out.first + downbeat(a, out, a->earliest, lastOut, a->barOut) * out.period;
        while (startOut - barOut >= a->earliest) startOut -= barOut;
    }
    if (inBeat) {
        made->tempoIn = 60.0 * SGMixRate / in.period;
        startIn = firstIn + in.first + downbeat(a, in, firstIn, a->end, a->barIn) * in.period;
        // A bar that starts just before the first beat heard is that bar, not the next; with an opening left out, there is
        // sound before it.
        while (startIn - barIn >= firstIn - (a->entry ? 0.5 : 0.1) * in.period) startIn -= barIn;
    }
    double turn = 0, handover = 0.5 * SGMixRate, speed = outBeat && inBeat ? speedTo(made->tempoOut, made->tempoIn) : 0;
    if (speed) {
        // Tempos this close are one tempo: the grid's own error is no smaller.
        if (fabs(speed - 1) < 0.0005) speed = 1;
        // A bar of the mix, at the tempo halfway: from one song's to the other's evenly, both take as many beats.
        double bar = barIn * 2 * speed / (1 + speed);
        for (int bars = (int)fmax(1, round(a->seconds * SGMixRate / bar)); bars >= 1; bars--) {
            double frames = bars * bar, taken = frames * (1 + speed) / 2, given = frames * (1 + 1 / speed) / 2;
            if (frames > SGMixLongest || startIn + given > a->end) continue;
            double at = nearest(startOut, barOut, a->exit, a->earliest, lastOut + 0.25 * SGMixRate - taken);
            if (at < 0) continue;
            made->out = (uint64_t)llround(at);
            made->frames = (uint32_t)frames;
            made->in = (uint64_t)llround(startIn + given) - made->frames;
            made->speed = speed;
            made->matched = true;
            // The bar line in the middle, where so much of the beats has gone by.
            double part = bars > 1 ? round(bars / 2.0) / bars : 0.5;
            turn = frames * (speed == 1 ? part : (sqrt(1 + part * (speed * speed - 1)) - 1) / (speed - 1));
            handover = in.period;
            break;
        }
    }
    if (!made->frames) {
        double room = fmin((double)(lastOut - a->earliest), (double)(a->end - firstIn)) / SGMixRate;
        double length = fmin(fmin(a->seconds, kPlainSeconds), room);
        if (length < kShortest) return false;
        made->frames = (uint32_t)(length * SGMixRate);
        uint64_t latest = lastOut - made->frames;
        made->out = a->exit < latest ? a->exit : latest;
        if (made->out < a->earliest) made->out = a->earliest;
        made->in = firstIn;
        turn = made->frames / 2.0;
        if (outBeat && inBeat) {
            // Two tempos cannot run together, but a bar of the next song can come in on a beat of the last one.
            double most = made->frames, bar = nearest(startIn - firstIn, barIn, turn, 0.3 * most, 0.7 * most);
            if (bar < 0) bar = nearest(startIn - firstIn, in.period, turn, 0.3 * most, 0.7 * most);
            double at = bar < 0 ? -1 : nearest(startOut - bar, out.period, made->out, a->earliest, latest);
            if (at >= 0) made->out = (uint64_t)llround(at), turn = bar, handover = in.period;
        }
    }

    Glide ending = {made->out, 1, made->speed, made->frames}, starting = {made->in + made->frames - 1, -1, 1 / made->speed, made->frames};
    int32_t *endingOffsets = stretchOffsets(a, ending), *startingOffsets = stretchOffsets(a, starting);
    float *old = malloc(made->frames * sizeof(float)), *new = malloc(made->frames * sizeof(float));
    bool ok = endingOffsets && startingOffsets && old && new;
    for (int c = 0; ok && c < 2; c++) {
        const float *ring = c ? a->right : a->left;
        stretch(ring, ending, old, endingOffsets);
        stretch(ring, starting, new, startingOffsets);
        blend(old, new, c ? right : left, made->frames, turn, handover);
    }
    free(endingOffsets), free(startingOffsets), free(old), free(new);
    return ok;
}
