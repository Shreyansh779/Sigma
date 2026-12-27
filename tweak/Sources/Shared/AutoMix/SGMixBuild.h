// The mix itself (AutoMix.h): from the sound held ahead, the end of one song and the start of the next made into one
// piece. It finds both songs' beats, starts the next song's first bar on a bar of the last one, and moves the two from
// the one's tempo to the other's together, their pitch kept, so each is at its own tempo where it is heard alone. The
// bass changes hands on the bar line in the middle, so two never play at once. Songs whose tempos are too far apart get
// a shorter blend at their own, turning where a beat of both falls; with no beat to follow, a plain one.
//
// Plain C and off the render thread: a mix is finished before any of it plays (SGMixEngine.h).
#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    const float *left, *right;   // SGMixEngine's ring
    uint64_t earliest;           // the mix may not start before this stream frame
    uint64_t exit;               // where one of the length asked for would best start
    uint64_t last, first;        // where the last song's sound ends, and where the next one starts
    uint64_t end;                // what has been read
    uint32_t entry;              // frames of the next song's opening to leave out
    double seconds;              // the length asked for
    // Spotify's analysis, 0 where it gave none: beats a minute, and a stream frame where a bar starts.
    double tempoOut, tempoIn;
    uint64_t barOut, barIn;
} SGMixAsk;

typedef struct {
    uint64_t out, in;            // the stream frames the mix starts at, in the last song and in the next
    uint32_t frames;
    bool matched;                // on the beat, or a plain blend
    double tempoOut, tempoIn;    // as heard in the sound, 0 where no beat was
    double speed;                // the last song's by the end of the mix
} SGMixMade;

// How long a mix to look for a place for, by Spotify's tempos (0 where it gave none): a blend at two tempos is shorter.
double SGMixLength(double tempoOut, double tempoIn, double seconds);
// Writes the mix to `left` and `right` (SGMixLongest frames each). NO when there is no room for one.
bool SGMixBuild(const SGMixAsk *ask, float *left, float *right, SGMixMade *made);
