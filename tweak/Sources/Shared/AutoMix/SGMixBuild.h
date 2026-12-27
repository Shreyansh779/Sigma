// The mix itself (AutoMix.h): from the sound held ahead, the end of one song and the start of the next made into one
// piece. It finds both songs' beats, starts the next song's first bar on a bar of the last one, plays the last one's
// end at the next one's tempo without moving its pitch, and hands the bass over halfway, so two never play at once.
// Songs whose tempos are too far apart, or with no beat to follow, get a shorter plain blend.
//
// Plain C and off the render thread: a mix is finished before any of it plays (SGMixEngine.h).
#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    const float *left, *right;   // SGMixEngine's ring
    uint64_t earliest;           // the mix may not start before this stream frame
    uint64_t exit;               // where one of the length asked for would best start
    uint64_t windsDown;          // where the last song has said what it had to, 0 where that is its end
    uint64_t boundary;           // where the next song starts, give or take 0.3 s
    uint64_t end;                // what has been read
    uint32_t entry;              // frames of the next song's opening to leave out
    double seconds;              // the length asked for
    // Spotify's analysis, 0 where it gave none: beats a minute, and a stream frame where a bar starts.
    double tempoOut, tempoIn;
    uint64_t barOut, barIn;
} SGMixAsk;

typedef struct {
    uint64_t out, in;            // the stream frames the mix starts at, in the last song and in the next
    uint64_t boundary;           // where the next song starts, as heard in the sound
    uint32_t frames;
    bool matched;                // on the beat, or a plain blend
    double tempoOut, tempoIn;    // as heard in the sound, 0 where no beat was
    double speed;                // the last song's, over the mix
} SGMixMade;

// Writes the mix to `left` and `right` (SGMixLongest frames each). NO when there is no room for one, or the next song is silent.
bool SGMixBuild(const SGMixAsk *ask, float *left, float *right, SGMixMade *made);
