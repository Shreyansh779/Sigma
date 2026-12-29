// SGBiquadRun takes both channels and up to four sections at once, and the tube eight frames at once. Neither may
// change what comes out, so each is held against its definition, a sample at a time, in blocks of every size.
#include "SGDSPDynamics.m"
#include <stdio.h>

enum { kFrames = 40 * kSGDSPEffectMaxFrames, kSections = 9 };
static float source[2][kFrames], expected[2][kFrames], got[2][kFrames];
static int failures;

static float noise(void) {
    static uint32_t seed = 1;
    seed = seed * 1664525u + 1013904223u;
    return (int32_t)seed / 2147483648.0f * 0.5f;
}

// The block that starts at `at`, the `n`th: every third a full one.
static uint32_t blockAt(int n, uint32_t at) {
    uint32_t frames = n % 3 ? 1 + (uint32_t)n * 37 % kSGDSPEffectMaxFrames : kSGDSPEffectMaxFrames;
    return frames < kFrames - at ? frames : kFrames - at;
}

static void compare(const char *what) {
    float most = 0;
    for (int c = 0; c < 2; c++) for (int i = 0; i < kFrames; i++) most = fmaxf(most, fabsf(expected[c][i] - got[c][i]));
    printf("%s %s: off by %g at most\n", most < 1e-5f ? "ok  " : "FAIL", what, most);
    failures += !(most < 1e-5f);
}

static void plainTube(const SGDSPTube *tube, const float *in, float *out) {
    static float shaped[2 * kFrames];
    for (int i = 0; i < 2 * kFrames; i++) {
        float sum = 0;
        for (int k = i % 2; k < kTaps && k <= i; k += 2) sum += sg_halfband[k] * in[(i - k) / 2];
        shaped[i] = (tanhf(2 * sum * tube->drive + kBias) - tube->offset) * tube->normalize;
    }
    double last = 0, y = 0;
    for (int n = 0; n < kFrames; n++) {
        float sum = 0;
        for (int k = 0; k < kTaps && k <= 2 * n; k++) sum += sg_halfband[k] * shaped[2 * n - k];
        y = sum - last + tube->dcCoefficient * y;
        last = sum;
        out[n] = (float)y;
    }
}

int main(void) {
    for (int i = 0; i < kFrames; i++) {
        source[0][i] = noise();
        source[1][i] = noise();
    }
    SGBiquad sections[kSections];
    for (int k = 0; k < kSections; k++) sections[k] = SGBiquadPeak(48000, 40 * pow(2, k), 1.4, k % 2 ? -5 : 6);
    for (int count = 1; count <= kSections; count++) {
        SGBiquadState one[2][kSections] = {{{0}}}, many[2][kSections] = {{{0}}};
        for (int c = 0; c < 2; c++) for (int i = 0; i < kFrames; i++) {
            float x = source[c][i];
            for (int k = 0; k < count; k++) x = (float)SGBiquadTick(&sections[k], &one[c][k], x);
            expected[c][i] = x;
        }
        memcpy(got, source, sizeof got);
        uint32_t at = 0;
        for (int n = 0; at < kFrames; n++) {
            uint32_t frames = blockAt(n, at);
            SGBiquadRun(sections, many[0], many[1], count, got[0] + at, got[1] + at, frames);
            at += frames;
        }
        char what[24];
        snprintf(what, sizeof what, "%d sections", count);
        compare(what);
    }

    SGDSPTube *tube = SGDSPTubeCreate(48000, 6);
    for (int c = 0; c < 2; c++) plainTube(tube, source[c], expected[c]);
    memcpy(got, source, sizeof got);
    uint32_t at = 0;
    for (int n = 0; at < kFrames; n++) {
        uint32_t frames = blockAt(n, at);
        SGDSPTubeRun(tube, got[0] + at, got[1] + at, frames);
        at += frames;
    }
    compare("the tube");
    puts(failures ? "FAILED" : "all passed");
    return failures != 0;
}
