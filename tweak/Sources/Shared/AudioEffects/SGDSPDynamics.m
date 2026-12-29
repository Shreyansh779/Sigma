#import "SGDSPEffects.h"
#import <Accelerate/Accelerate.h>
#import <math.h>
#import <pthread.h>
#import <stdlib.h>
#import <string.h>

#pragma mark - the compander

enum { kBands = 7, kCrossovers = kBands - 1, kCompanderStep = 16 };
static const double kMostDB = 12, kQuietDB = -70;

struct SGDSPCompander {
    double rate;
    SGBiquad lows[kCrossovers], highs[kCrossovers], passes[kCrossovers];
    SGBiquadState lowStates[2][kCrossovers][2], highStates[2][kCrossovers][2], passStates[2][15];
    double amount[kBands], fast[kBands], slow[kBands], gain[kBands];
    double attack, release, settle;
    bool primed;
    float bands[kBands][2][kSGDSPEffectMaxFrames];
};

SGDSPCompander *SGDSPCompanderCreate(double rate, double timeConstant, const double frequencies[7], const double gains[7]) {
    SGDSPCompander *compander = calloc(1, sizeof *compander);
    if (!compander) return NULL;
    compander->rate = rate;
    for (int k = 0; k < kCrossovers; k++) {
        double crossover = sqrt(frequencies[k] * frequencies[k + 1]);
        compander->lows[k] = SGBiquadLowPass(rate, crossover, M_SQRT1_2);
        compander->highs[k] = SGBiquadHighPass(rate, crossover, M_SQRT1_2);
        compander->passes[k] = SGBiquadAllPass(rate, crossover, M_SQRT1_2);
    }
    for (int b = 0; b < kBands; b++) compander->gain[b] = 1;
    SGDSPCompanderSet(compander, timeConstant, gains);
    return compander;
}

void SGDSPCompanderSet(SGDSPCompander *compander, double timeConstant, const double gains[7]) {
    double rate = compander->rate, time = fmax(timeConstant, 0.01);
    compander->attack = 1 - exp(-1 / (0.1 * time * rate));
    compander->release = 1 - exp(-1 / (time * rate));
    compander->settle = 1 - exp(-1 / (10 * time * rate));
    for (int b = 0; b < kBands; b++) compander->amount[b] = 0.6 * gains[b];
}

// Each channel into seven bands: a Linkwitz-Riley low pass off what is left at each crossover, the rest
// passing on. A band then goes through the allpasses of the crossovers above it, so the sum is flat.
static void split(SGDSPCompander *compander, const float *left, const float *right, uint32_t frames) {
    float (*rest)[kSGDSPEffectMaxFrames] = compander->bands[kBands - 1];
    memcpy(rest[0], left, frames * sizeof(float));
    memcpy(rest[1], right, frames * sizeof(float));
    int pass = 0;
    for (int k = 0; k < kCrossovers; k++) {
        float (*band)[kSGDSPEffectMaxFrames] = compander->bands[k];
        memcpy(band[0], rest[0], frames * sizeof(float));
        memcpy(band[1], rest[1], frames * sizeof(float));
        // A Linkwitz-Riley filter is the same section twice.
        const SGBiquad lows[2] = {compander->lows[k], compander->lows[k]}, highs[2] = {compander->highs[k], compander->highs[k]};
        SGBiquadRun(lows, compander->lowStates[0][k], compander->lowStates[1][k], 2, band[0], band[1], frames);
        SGBiquadRun(highs, compander->highStates[0][k], compander->highStates[1][k], 2, rest[0], rest[1], frames);
    }
    for (int k = 0; k < kCrossovers - 1; k++) {
        int above = kCrossovers - 1 - k;
        SGBiquadRun(&compander->passes[k + 1], &compander->passStates[0][pass], &compander->passStates[1][pass], above,
                    compander->bands[k][0], compander->bands[k][1], frames);
        pass += above;
    }
}

void SGDSPCompanderRun(void *state, float *left, float *right, uint32_t frames) {
    SGDSPCompander *compander = state;
    split(compander, left, right, frames);
    memset(left, 0, frames * sizeof(float));
    memset(right, 0, frames * sizeof(float));
    for (int b = 0; b < kBands; b++) {
        float *l = compander->bands[b][0], *r = compander->bands[b][1];
        for (uint32_t start = 0; start < frames; start += kCompanderStep) {
            uint32_t end = start + kCompanderStep < frames ? start + kCompanderStep : frames;
            double fast = compander->fast[b], slow = compander->slow[b];
            for (uint32_t i = start; i < end; i++) {
                double power = 0.5 * ((double)l[i] * l[i] + (double)r[i] * r[i]);
                fast += (power - fast) * (power > fast ? compander->attack : compander->release);
                slow += (power - slow) * compander->settle;
            }
            // The running level starts where the band is, not from silence.
            if (!compander->primed) slow = fast;
            compander->fast[b] = fast;
            compander->slow[b] = slow;
            double fastDB = 10 * log10(fast + 1e-12), slowDB = 10 * log10(slow + 1e-12);
            double gainDB = fmax(-kMostDB, fmin(kMostDB, -compander->amount[b] * (fastDB - slowDB)));
            if (fastDB < kQuietDB && gainDB > 0) gainDB = 0;
            double from = compander->gain[b], to = pow(10, gainDB / 20), step = (to - from) / (end - start);
            for (uint32_t i = start; i < end; i++) {
                float g = (float)(from + step * (i - start + 1));
                left[i] += l[i] * g;
                right[i] += r[i] * g;
            }
            compander->gain[b] = to;
        }
    }
    compander->primed = true;
}

#pragma mark - the tube

enum { kTaps = 64, kPhaseHistory = kTaps / 2 };
static const float kBias = 0.25f;

// The filter of both the doubling and the halving: a low pass at a quarter of the doubled rate, minimum
// phase, so it delays by a few samples rather than half its length. Made once, the same at every rate.
static float sg_halfband[kTaps];

static double besselI0(double x) {
    double sum = 1, term = 1;
    for (int k = 1; k < 30; k++) {
        term *= (x / (2 * k)) * (x / (2 * k));
        sum += term;
    }
    return sum;
}

static void designHalfband(void) {
    enum { kLength = 63, kLog2n = 12 };
    double linear[kLength], sum = 0, beta = 7;
    for (int n = 0; n < kLength; n++) {
        int m = n - kLength / 2;
        double sinc = m ? sin(M_PI * m / 2) / (M_PI * m) : 0.5;
        double x = (double)m / (kLength / 2);
        linear[n] = sinc * besselI0(beta * sqrt(fmax(0, 1 - x * x))) / besselI0(beta);
        sum += linear[n];
    }
    double magnitude[(1 << kLog2n) / 2 + 1];
    for (int k = 0; k <= (1 << kLog2n) / 2; k++) {
        double re = 0, im = 0, w = 2 * M_PI * k / (1 << kLog2n);
        for (int n = 0; n < kLength; n++) {
            re += linear[n] / sum * cos(w * n);
            im -= linear[n] / sum * sin(w * n);
        }
        magnitude[k] = hypot(re, im);
    }
    SGDSPMinimumPhase(magnitude, kLog2n, sg_halfband, kTaps);
}

struct SGDSPTube {
    float drive, normalize, offset;
    double dcCoefficient, dcIn[2], dcOut[2];
    float input[2][kPhaseHistory + kSGDSPEffectMaxFrames];
    float doubled[2][2][kPhaseHistory + kSGDSPEffectMaxFrames];   // a channel's even samples, then its odd ones
};

SGDSPTube *SGDSPTubeCreate(double rate, double driveDB) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, designHalfband);
    SGDSPTube *tube = calloc(1, sizeof *tube);
    if (!tube) return NULL;
    tube->dcCoefficient = exp(-2 * M_PI * 10 / rate);
    SGDSPTubeSet(tube, driveDB);
    return tube;
}

// A full scale sound at 0 dB of drive reaches half way up the curve; the output is scaled back by the
// curve's slope at rest, so quiet sounds keep their level.
void SGDSPTubeSet(SGDSPTube *tube, double driveDB) {
    double drive = 0.5 * pow(10, driveDB / 20), slope = 1 - tanh(kBias) * tanh(kBias);
    tube->drive = (float)drive;
    tube->normalize = (float)(1 / (drive * slope));
    tube->offset = tanhf(kBias);
}

// The filters' sums, four frames at a time. A block's last group runs past its frames into the rest of the
// buffers, and what it finds there is not used.
typedef float SGWide __attribute__((vector_size(16)));
enum { kLanes = sizeof(SGWide) / sizeof(float) };
_Static_assert(kSGDSPEffectMaxFrames % kLanes == 0, "the last group stays inside the buffers");

static inline SGWide wideAt(const float *x) {
    SGWide wide;
    memcpy(&wide, x, sizeof wide);
    return wide;
}

static void shape(SGDSPTube *tube, int channel, float *lane, uint32_t frames) {
    float *input = tube->input[channel] + kPhaseHistory;
    float *even = tube->doubled[channel][0] + kPhaseHistory, *odd = tube->doubled[channel][1] + kPhaseHistory;
    memcpy(input, lane, frames * sizeof(float));
    // Doubled: each output phase is every other tap over the input, times two for the zeros stuffed between.
    float gain = 2 * tube->drive;
    for (uint32_t n = 0; n < frames; n += kLanes) {
        SGWide evens = {0}, odds = {0};
        for (int k = 0; k < kTaps / 2; k++) {
            SGWide x = wideAt(input + n - k);
            evens += sg_halfband[2 * k] * x;
            odds += sg_halfband[2 * k + 1] * x;
        }
        evens = evens * gain + kBias;
        odds = odds * gain + kBias;
        memcpy(even + n, &evens, sizeof evens);
        memcpy(odd + n, &odds, sizeof odds);
    }
    int count = (int)frames;
    vvtanhf(even, even, &count);
    vvtanhf(odd, odd, &count);
    for (int i = 0; i < count; i++) {
        even[i] = (even[i] - tube->offset) * tube->normalize;
        odd[i] = (odd[i] - tube->offset) * tube->normalize;
    }
    // Halved: the same filter, every other output.
    double in = tube->dcIn[channel], out = tube->dcOut[channel];
    for (uint32_t n = 0; n < frames; n += kLanes) {
        SGWide sum = {0};
        for (int k = 0; k < kTaps / 2; k++) {
            sum += sg_halfband[2 * k] * wideAt(even + n - k);
            sum += sg_halfband[2 * k + 1] * wideAt(odd + n - k - 1);
        }
        for (uint32_t i = 0; i < kLanes && n + i < frames; i++) {
            out = sum[i] - in + tube->dcCoefficient * out;
            in = sum[i];
            lane[n + i] = (float)out;
        }
    }
    tube->dcIn[channel] = in;
    tube->dcOut[channel] = out;
    memmove(input - kPhaseHistory, input - kPhaseHistory + frames, kPhaseHistory * sizeof(float));
    memmove(even - kPhaseHistory, even - kPhaseHistory + frames, kPhaseHistory * sizeof(float));
    memmove(odd - kPhaseHistory, odd - kPhaseHistory + frames, kPhaseHistory * sizeof(float));
}

void SGDSPTubeRun(void *state, float *left, float *right, uint32_t frames) {
    SGDSPTube *tube = state;
    shape(tube, 0, left, frames);
    shape(tube, 1, right, frames);
}
