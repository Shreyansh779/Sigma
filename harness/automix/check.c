// AutoMix's engine and mixer on made-up songs, against a stand-in for Spotify's mixer. check.sh runs it.
#include "../../tweak/Sources/Shared/AutoMix/SGMixEngine.h"
#include "../../tweak/Sources/Shared/AutoMix/SGMixBuild.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures;
#define CHECK(ok, ...) do { bool good = (ok); if (!good) failures++; printf("%s ", good ? "ok  " : "FAIL"); printf(__VA_ARGS__); printf("\n"); } while (0)

// The stream Spotify's mixer hands over: song after song with no gap.
static float *stream;
static uint64_t length, handed;
static uint32_t most = UINT32_MAX;   // what the decoder has ready for one render
static uint32_t ready;
static int32_t pull(void *context, uint32_t frames, float *left, float *right, uint32_t *got) {
    uint32_t count = frames < ready ? frames : ready;
    if (handed + count > length) count = (uint32_t)(length - handed);
    for (uint32_t i = 0; i < count; i++) left[i] = stream[handed + i], right[i] = -stream[handed + i] * 0.5f;
    handed += count;
    if (ready != UINT32_MAX) ready -= count;
    *got = count;
    return 0;
}

static float noise(void) { return rand() / (float)RAND_MAX * 2 - 1; }

// Four to the floor: a kick on each beat, louder on the bar, a hat between, a chord held under it.
static void song(uint64_t at, double seconds, double tempo, double first, double pitch, bool drums, bool messy) {
    uint64_t count = (uint64_t)(seconds * SGMixRate);
    double beat = 60 / tempo;
    for (uint64_t i = 0; i < count; i++) {
        double t = (double)i / SGMixRate, since = fmod(t - first + 1000 * beat, beat);
        long number = lround(floor((t - first) / beat + 1e-9));
        float x = 0.08f * (float)(sin(2 * M_PI * pitch * t) + sin(2 * M_PI * pitch * 1.5 * t));
        if (drums && t >= first) {
            x += (float)((number % 4 ? 0.4 : 0.6) * exp(-since * 18) * sin(2 * M_PI * 55 * since));
            double off = fmod(since + beat / 2, beat);
            x += 0.1f * noise() * (float)exp(-off * 80);
        }
        if (messy) {
            // A changing line off the beat, a syncopated second drum and a bed of noise, all louder than the kick's tail.
            double eighth = beat / 2, on = fmod(t - first + 1000 * beat + 0.031, eighth * 3);
            x = 0.6f * x + 0.2f * (float)(sin(2 * M_PI * pitch * pow(2, ((number * 7) % 5) / 12.0) * t) * exp(-on * 4))
                + 0.15f * noise() * (float)exp(-fmod(t - first + 1000 * beat, beat * 0.75) * 40) + 0.04f * noise();
        }
        stream[at + i] = x;
    }
}

static float *heard;
static uint64_t heardCount;
static double now = 1000;
static void render(uint32_t frames) {
    static float right[4096];
    uint32_t got;
    ready = most;
    SGMixRender(frames, heard + heardCount, right, &got, pull, NULL, now);
    heardCount += got;
    now += (double)frames / SGMixRate;
}

// Kick energy in the 30 ms from 10 ms before each beat, over the 30 ms before those: a kick may land 10 ms early.
static double strength(const float *x, double at, double tempo, int beats) {
    double after = 0, before = 0;
    for (int b = 0; b < beats; b++) {
        int64_t i = (int64_t)(at + b * 60 / tempo * SGMixRate) - SGMixRate / 100;
        for (int k = 0; k < 1323; k++) after += x[i + k] * x[i + k], before += x[i - 1323 + k] * x[i - 1323 + k];
    }
    return after / (before + 1e-9);
}

typedef struct { double tempoA, tempoB, lengthA, firstA, firstB; bool drumsB, prior, messy; } Case;

static void transition(const char *name, Case c, bool expectMatched) {
    printf("-- %s\n", name);
    SGMixFlush();
    uint64_t a = handed, b = a + (uint64_t)(c.lengthA * SGMixRate);
    song(a, c.lengthA, c.tempoA, c.firstA, 220, true, c.messy);
    song(b, 60, c.tempoB, c.firstB, 247, c.drumsB, c.messy);
    length = b + 60 * SGMixRate;
    uint64_t start = heardCount;
    double jumped = SGMixJumped();
    uint64_t exit = b - 12 * SGMixRate;
    SGMixReadAhead(0, exit - 14 * SGMixRate, b - 3 * SGMixRate / 2);
    SGMixReadAhead(1, exit - 7 * SGMixRate, b + 14 * SGMixRate);
    while (SGMixRead().read < b + 14 * SGMixRate && SGMixRead().heard < exit) render(1024);
    SGMixStatus s = SGMixRead();
    CHECK(s.read == b + 14 * SGMixRate, "read ahead with %.1f s to spare", (exit - (double)s.heard) / SGMixRate);
    CHECK(!memcmp(heard + start, stream + a, (heardCount - start) * sizeof(float)), "the song itself is untouched while read ahead");
    double lead = SGMixLeadAt(now), held = (double)(s.read - s.heard) / SGMixRate;
    CHECK(fabs(lead - held) < 0.03, "the clock's lead is what is held (%.2f, %.2f s)", lead, held);

    SGMixAsk ask = {.left = SGMixRingLeft(), .right = SGMixRingRight(), .earliest = s.heard + SGMixRate, .exit = exit,
                    .boundary = b + 5000, .end = s.read, .seconds = 8};
    if (c.prior) ask.tempoOut = c.tempoA / 2, ask.tempoIn = c.tempoB, ask.barOut = a + (uint64_t)((c.firstA + 240 / c.tempoA) * SGMixRate), ask.barIn = b + (uint64_t)(c.firstB * SGMixRate);
    SGMixMade made;
    bool built = SGMixBuild(&ask, SGMixBufferLeft(), SGMixBufferRight(), &made);
    CHECK(built, "a mix of %.1f s, %s, %.2f into %.2f BPM, speed %.4f, from %.1f s before the end", made.frames / (double)SGMixRate,
          made.matched ? "matched" : "plain", made.tempoOut, made.tempoIn, made.speed, ((double)b - made.out) / SGMixRate);
    CHECK(made.matched == expectMatched, "matched as expected");
    if (!made.matched) CHECK(fabs((double)made.out + made.frames - (double)b) < 5000 + 0.3 * SGMixRate, "a plain blend ends with the last song, as near as it is known");
    if (made.matched) {
        double beatA = 60 / c.tempoA * SGMixRate, beatB = 60 / c.tempoB * SGMixRate;
        double offA = remainder((double)made.out - a - c.firstA * SGMixRate, 4 * beatA) / SGMixRate * 1000;
        double offB = remainder((double)made.in - b - c.firstB * SGMixRate, 4 * beatB) / SGMixRate * 1000;
        CHECK(fabs(offA - offB) < 8, "bars meet within %.1f ms (%.1f, %.1f)", fabs(offA - offB), offA, offB);
        CHECK(fabs(made.speed - c.tempoB / c.tempoA) < 0.002, "the tempo is right");
        CHECK(strength(SGMixBufferLeft(), beatB, c.tempoB, 6) > (c.messy ? 2 : 5), "the last song's beats fall on the next one's grid (%.0f)", strength(SGMixBufferLeft(), beatB, c.tempoB, 6));
    }
    float most_ = 0;
    for (uint32_t i = 0; i < made.frames; i++) most_ = fmaxf(most_, fabsf(SGMixBufferLeft()[i]));
    CHECK(most_ <= 1, "no clipping (%.2f)", most_);
    CHECK(SGMixArm(made.out, made.in, made.frames, s.generation), "armed");
    uint64_t mixStart = start + (made.out - a);
    while (heardCount < mixStart + made.frames + 40 * SGMixRate) render(1024);
    // Where each song is by the stream, whatever Spotify's clock says of it.
    double at = now, place = SGMixHeardAt(&at, SGMixJumped()) - (double)b, real = (double)made.in - (double)b + (double)(heardCount - mixStart);
    CHECK(fabs(place - real) < 1, "the next song's place is known (%.2f s in)", place / SGMixRate);
    at = now;
    CHECK(fabs(SGMixHeardAt(&at, jumped) - (double)a - (double)(heardCount - start)) < 1, "and the last one's, as if there were no mix");
    CHECK(!memcmp(heard + start, stream + a, (mixStart - start) * sizeof(float)), "the last song whole up to the mix");
    CHECK(!memcmp(heard + mixStart, SGMixBufferLeft(), made.frames * sizeof(float)), "the mix itself");
    uint64_t after = mixStart + made.frames;
    CHECK(!memcmp(heard + after, stream + made.in + made.frames, (heardCount - after) * sizeof(float)), "the next song whole after it");
    // No step at a join bigger than the songs make themselves.
    float jumpIn = fabsf(heard[mixStart] - heard[mixStart - 1]), jumpOut = fabsf(heard[after] - heard[after - 1]), own = 0;
    for (int i = 1; i < 44100; i++) own = fmaxf(own, fmaxf(fabsf(stream[made.out + i] - stream[made.out + i - 1]), fabsf(stream[made.in + i] - stream[made.in + i - 1])));
    CHECK(jumpIn <= own * 1.05 && jumpOut <= own * 1.05, "no click at either join (%.3f, %.3f, the songs' own %.3f)", jumpIn, jumpOut, own);
    s = SGMixRead();
    CHECK(s.heard == s.read, "the lead has drained");
    // A report made during the read-ahead still gives the right place.
    CHECK(fabs(SGMixLeadAt(now) ) < 0.01, "and a new report needs no correction (%.3f)", SGMixLeadAt(now));
}

int main(void) {
    stream = calloc(1500u * SGMixRate, sizeof(float));
    heard = calloc(1500u * SGMixRate, sizeof(float));
    CHECK(SGMixMake(), "made");
    length = 1500u * SGMixRate;
    for (uint64_t i = 0; i < length; i++) stream[i] = noise();
    for (int i = 0; i < 50; i++) render(1024);
    CHECK(!memcmp(heard, stream, heardCount * sizeof(float)), "straight through with nothing to do");

    // Read ahead, then nothing comes of it: every sample still plays.
    SGMixReadAhead(0, handed, handed + 20 * SGMixRate);
    for (int i = 0; i < 100; i++) render(1024);
    CHECK(SGMixRead().read - SGMixRead().heard > 5 * SGMixRate, "ahead by %.1f s", (SGMixRead().read - SGMixRead().heard) / (double)SGMixRate);
    SGMixStandDown();
    for (int i = 0; i < 2500; i++) render(777);
    CHECK(!memcmp(heard, stream, heardCount * sizeof(float)) && SGMixRead().read == SGMixRead().heard, "stood down: nothing lost, the lead drained");

    // A seek while ahead drops what is held.
    SGMixReadAhead(0, handed, handed + 20 * SGMixRate);
    for (int i = 0; i < 20; i++) render(1024);
    uint64_t was = SGMixRead().read, before = heardCount;
    SGMixFlush();
    CHECK(!SGMixArm(was + 1, was + 2, 1, SGMixRead().generation - 1), "a mix from before a seek is refused");
    render(1024);
    CHECK(!memcmp(heard + before, stream + was, 1024 * sizeof(float)), "a flush goes on from what Spotify hands over next");
    CHECK(fabs(SGMixLeadAt(now)) < 0.03, "with no lead");

    Case same = {120, 120, 70, 0.3, 0.5, true, false, false};
    transition("same tempo", same, true);
    Case near = {124, 118, 70, 0.2, 0.7, true, false, false};
    transition("124 into 118", near, true);
    Case messy = {107, 112, 70, 0.31, 0.45, true, false, true};
    transition("a busy mix, 107 into 112", messy, true);
    Case priors = {96, 100, 70, 0.4, 0.1, true, true, false};
    transition("96 into 100, with Spotify's analysis, half tempo", priors, true);
    Case far = {90, 125, 70, 0.4, 0.4, true, false, false};
    transition("too far apart", far, false);
    Case none = {120, 120, 70, 0.3, 0, false, false, false};
    transition("no beat to follow", none, false);

    // Nothing but silence after the last song: no mix is made into it.
    uint64_t silent = handed;
    song(silent, 40, 120, 0, 220, true, false);
    memset(stream + silent + 40 * SGMixRate, 0, 20 * SGMixRate * sizeof(float));
    length = silent + 60 * SGMixRate;
    SGMixReadAhead(0, handed, silent + 40 * SGMixRate);
    while (SGMixRead().heard < silent + 20 * SGMixRate) render(1024);
    SGMixReadAhead(0, SGMixRead().heard, silent + 54 * SGMixRate);
    while (SGMixRead().read < silent + 54 * SGMixRate) render(1024);
    SGMixAsk ask = {.left = SGMixRingLeft(), .right = SGMixRingRight(), .earliest = SGMixRead().heard + SGMixRate, .exit = silent + 31 * SGMixRate,
                    .boundary = silent + 40 * SGMixRate, .end = SGMixRead().read, .seconds = 8};
    SGMixMade made;
    CHECK(!SGMixBuild(&ask, SGMixBufferLeft(), SGMixBufferRight(), &made), "no mix into silence");
    printf("%s\n", failures ? "FAILED" : "all passed");
    return failures != 0;
}
