// AutoMix's engine and mixer on made-up songs, against a stand-in for Spotify's mixer. check.sh runs it.
#include "song.h"
#include "../../tweak/Sources/Shared/AutoMix/SGMixBuild.h"
#include <stdio.h>
#include <string.h>

static int failures;
#define CHECK(ok, ...) do { bool good = (ok); if (!good) failures++; printf("%s ", good ? "ok  " : "FAIL"); printf(__VA_ARGS__); printf("\n"); } while (0)

// The stream Spotify's mixer hands over: song after song with no gap. What it has not ready it gives as zeros, and says
// nothing of it.
static float *stream;
static uint64_t length, handed;
static uint32_t most = UINT32_MAX;   // what the decoder has ready for one render
static uint32_t ready;
static int32_t pull(void *context, uint32_t frames, float *left, float *right, uint32_t *got) {
    uint32_t count = frames < ready ? frames : ready;
    if (handed + count > length) count = (uint32_t)(length - handed);
    for (uint32_t i = 0; i < frames; i++) left[i] = i < count ? stream[handed + i] : 0, right[i] = -left[i] * 0.5f;
    handed += count;
    if (ready != UINT32_MAX) ready -= count;
    if (got) *got = frames;
    return 0;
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

// Kick energy in the 30 ms from 10 ms before each beat, over the 30 ms before those: a kick may land 10 ms early. The
// beats go evenly from `beat` frames apart to `beat` / `speed` over the mix.
static double strength(const float *x, uint32_t frames, double beat, double speed) {
    double after = 0, before = 0;
    for (int n = 1;; n++) {
        double at = speed == 1 ? n * beat : frames * (sqrt(1 + 2 * n * beat * (speed - 1) / frames) - 1) / (speed - 1);
        int64_t i = (int64_t)at - SGMixRate / 100;
        if (i + 1323 > frames) return after / (before + 1e-9);
        for (int k = 0; k < 1323; k++) after += x[i + k] * x[i + k], before += x[i - 1323 + k] * x[i - 1323 + k];
    }
}

typedef struct { double tempoA, tempoB, lengthA, firstA, firstB; bool drumsB, prior, messy; } Case;

static void transition(const char *name, Case c, bool expectMatched) {
    printf("-- %s\n", name);
    SGMixFlush();
    uint64_t a = handed, b = a + (uint64_t)(c.lengthA * SGMixRate);
    song(stream + a, c.lengthA, c.tempoA, c.firstA, 220, true, c.messy);
    song(stream + b, 60, c.tempoB, c.firstB, 247, c.drumsB, c.messy);
    length = b + 60 * SGMixRate;
    uint64_t start = heardCount;
    double jumped = SGMixJumped();
    uint64_t exit = b - 12 * SGMixRate;
    while (SGMixRead().heard < exit - 11 * SGMixRate) render(1024);
    SGMixReadAhead(b + 14 * SGMixRate, SGMixFastest);
    while (SGMixRead().read < b + 14 * SGMixRate && SGMixRead().heard < exit) render(1024);
    SGMixStatus s = SGMixRead();
    CHECK(s.read == b + 14 * SGMixRate, "read ahead with %.1f s to spare", (exit - (double)s.heard) / SGMixRate);
    CHECK(!memcmp(heard + start, stream + a, (heardCount - start) * sizeof(float)), "the song itself is untouched while read ahead");
    double lead = SGMixLeadAt(now), held = (double)(s.read - s.heard) / SGMixRate;
    CHECK(fabs(lead - held) < 0.03, "the clock's lead is what is held (%.2f, %.2f s)", lead, held);

    SGMixAsk ask = {.left = SGMixRingLeft(), .right = SGMixRingRight(), .earliest = s.heard + SGMixRate, .exit = exit,
                    .last = b, .first = b, .end = s.read, .seconds = 8};
    if (c.prior) ask.tempoOut = c.tempoA / 2, ask.tempoIn = c.tempoB, ask.barOut = a + (uint64_t)((c.firstA + 240 / c.tempoA) * SGMixRate), ask.barIn = b + (uint64_t)(c.firstB * SGMixRate);
    SGMixMade made;
    bool built = SGMixBuild(&ask, SGMixBufferLeft(), SGMixBufferRight(), &made);
    CHECK(built, "a mix of %.1f s, %s, %.2f into %.2f BPM, speed %.4f, from %.1f s before the end", made.frames / (double)SGMixRate,
          made.matched ? "matched" : "plain", made.tempoOut, made.tempoIn, made.speed, ((double)b - made.out) / SGMixRate);
    CHECK(made.matched == expectMatched, "matched as expected");
    double beatA = 60 / c.tempoA * SGMixRate, beatB = 60 / c.tempoB * SGMixRate;
    if (!made.matched) CHECK(fabs((double)made.out - (double)exit) < beatA, "a plain blend starts where it was to, or as late as it fits");
    if (made.matched) {
        // Where the next song's sound in the mix starts: it is taken back from the end.
        double began = made.in + made.frames * (1 - (1 + 1 / made.speed) / 2);
        double offA = remainder((double)made.out - a - c.firstA * SGMixRate, 4 * beatA) / SGMixRate * 1000;
        double offB = remainder(began - b - c.firstB * SGMixRate, 4 * beatB) / SGMixRate * 1000;
        CHECK(fabs(offA - offB) < 8, "bars meet within %.1f ms (%.1f, %.1f)", fabs(offA - offB), offA, offB);
        CHECK(fabs(made.speed - c.tempoB / c.tempoA) < 0.002, "the tempo is right");
        double beats = strength(SGMixBufferLeft(), made.frames, beatA, made.speed);
        CHECK(beats > (c.messy ? 2 : 5), "both songs' beats fall together through the mix (%.0f)", beats);
    } else if (c.drumsB) {
        double best = INFINITY;   // of the next song's beats in the middle, the one nearest a beat of the last song's
        for (double at = b + c.firstB * SGMixRate - made.in; at < 0.7 * made.frames; at += beatB)
            if (at >= 0.3 * made.frames) best = fmin(best, fabs(remainder(made.out + at - a - c.firstA * SGMixRate, beatA)));
        CHECK(best / SGMixRate < 0.012, "a beat of both falls together in the middle (%.1f ms)", best / SGMixRate * 1000);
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

    // Read ahead, then nothing comes of it: every sample still plays. Less is ready than is asked for, and a stretch of
    // the song is silent.
    memset(stream + handed + 8 * SGMixRate + 100, 0, 1.3 * SGMixRate * sizeof(float));
    most = 3000;
    SGMixReadAhead(handed + 20 * SGMixRate, SGMixFastest);
    for (int i = 0; i < 400; i++) render(1024);
    CHECK(SGMixRead().read - SGMixRead().heard > 5 * SGMixRate, "ahead by %.1f s", (SGMixRead().read - SGMixRead().heard) / (double)SGMixRate);
    SGMixStandDown();
    for (int i = 0; i < 2500; i++) render(777);
    CHECK(!memcmp(heard, stream, heardCount * sizeof(float)) && SGMixRead().read == SGMixRead().heard, "stood down: nothing lost, the lead drained");
    most = UINT32_MAX;

    // A lead that is to be kept is.
    SGMixKeep(3 * SGMixRate);
    for (int i = 0; i < 500; i++) render(1024);
    CHECK(SGMixRead().read - SGMixRead().heard == 3 * SGMixRate, "a lead kept at %.2f s", (SGMixRead().read - SGMixRead().heard) / (double)SGMixRate);
    CHECK(!memcmp(heard, stream, heardCount * sizeof(float)), "with nothing lost");
    SGMixKeep(0);
    for (int i = 0; i < 500; i++) render(1024);

    // A seek while ahead drops what is held.
    SGMixReadAhead(handed + 20 * SGMixRate, SGMixFastest);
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
    Case wide = {104, 118, 70, 0.4, 0.25, true, false, false};
    transition("104 into 118", wide, true);
    Case slower = {126, 111, 70, 0.1, 0.6, true, false, true};
    transition("a busy mix, 126 into 111", slower, true);
    Case none = {120, 120, 70, 0.3, 0, false, false, false};
    transition("no beat to follow", none, false);

    // A song that is all but silent for as long as was read of it: the last one fades out over that.
    uint64_t quiet = handed;
    song(stream + quiet, 40, 120, 0, 220, true, false);
    for (uint64_t i = 40 * SGMixRate; i < 60 * SGMixRate; i++) stream[quiet + i] = (i & 1 ? 1e-6f : -1e-6f) * (i < 53 * SGMixRate ? 1 : 1e5f);
    length = quiet + 60 * SGMixRate;
    while (SGMixRead().heard < quiet + 25 * SGMixRate) render(1024);
    SGMixReadAhead(quiet + 54 * SGMixRate, SGMixFastest);
    while (SGMixRead().read < quiet + 54 * SGMixRate) render(1024);
    SGMixAsk ask = {.left = SGMixRingLeft(), .right = SGMixRingRight(), .earliest = SGMixRead().heard + SGMixRate, .exit = quiet + 34 * SGMixRate,
                    .last = quiet + 40 * SGMixRate, .first = quiet + 40 * SGMixRate, .end = SGMixRead().read, .seconds = 8};
    SGMixMade made;
    CHECK(SGMixBuild(&ask, SGMixBufferLeft(), SGMixBufferRight(), &made) && !made.matched && made.in == ask.first && fabs((double)made.out - (double)ask.exit) < SGMixRate / 2,
          "a plain fade into one all but silent, within a beat of where it was to be");
    printf("%s\n", failures ? "FAILED" : "all passed");
    return failures != 0;
}
