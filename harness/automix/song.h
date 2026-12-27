// A made-up song for the checks.
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include "../../tweak/Sources/Shared/AutoMix/SGMixEngine.h"

static float noise(void) { return rand() / (float)RAND_MAX * 2 - 1; }

// Four to the floor: a kick on each beat, louder on the bar, a hat between, a chord held under it.
static void song(float *to, double seconds, double tempo, double first, double pitch, bool drums, bool messy) {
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
        to[i] = x;
    }
}
