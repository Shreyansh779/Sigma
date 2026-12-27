// AutoMix's read-ahead (AutoMix.h): Spotify's sound pulled ahead of what plays, through the change of track, and
// the finished mix (SGMixBuild.h) played in place of the end of one song and the start of the next. Nothing of
// Spotify's is told to skip or seek, so with no mix ready the sound held plays on exactly as Spotify made it.
//
// Every frame pulled has an index, counted from launch: the stream. Plain C, so harness/automix runs it anywhere.
// Threading: SGMixRender on the render thread, SGMixFlush on any, the rest on the main thread.
#pragma once
#include <stdbool.h>
#include <stdint.h>

enum { SGMixRate = 44100, SGMixRing = 1 << 21, SGMixLongest = 13 * SGMixRate };   // the ring holds 47 s

// Fills up to `frames` and says how many in `got`: fewer when Spotify has not decoded more. 0 for no error.
typedef int32_t (*SGMixPull)(void *context, uint32_t frames, float *left, float *right, uint32_t *got);

// Makes the buffers, once; NO without the memory. Until then nothing below does anything.
bool SGMixMake(void);
int32_t SGMixRender(uint32_t frames, float *left, float *right, uint32_t *got, SGMixPull pull, void *context, double now);

// From stream frame `at` on, reads ahead up to `to`. Two of them, 0 and 1.
void SGMixReadAhead(int gate, uint64_t at, uint64_t to);
// No more reading ahead and no mix: what is held plays on, and the lead drains.
void SGMixStandDown(void);
// Drops what is held: Spotify seeks, skips or stops.
void SGMixFlush(void);

typedef struct {
    uint64_t heard, read;    // the stream frame playing next, and the next one to be pulled
    uint32_t generation;     // counts the flushes
    bool armed, mixing;
    double renderedAt;       // the last render's `now`, 0 before the first
    uint32_t burst;          // the most frames one render of that size reads
} SGMixStatus;
SGMixStatus SGMixRead(void);
// How far Spotify's clock runs ahead of what is heard, in seconds, for a report it made at `at`.
double SGMixLeadAt(double at);
// The stream frame pulled next at `at`.
double SGMixReadAt(double at);
// The stream frame heard at `at`, `at` moved up to the oldest the engine remembers. `jumped` is what the mixes so far
// have jumped over, from SGMixJumped: as it was before a mix, the last song runs on as if there were none.
double SGMixHeardAt(double *at, double jumped);
double SGMixJumped(void);

// The ring, for SGMixBuild: frame i is at i & (SGMixRing - 1).
const float *SGMixRingLeft(void), *SGMixRingRight(void);
// Where the next mix is written. Only while neither armed nor mixing.
float *SGMixBufferLeft(void), *SGMixBufferRight(void);
// Plays the first `frames` of the buffer from stream frame `out` on, then the stream from `in` + `frames`.
bool SGMixArm(uint64_t out, uint64_t in, uint32_t frames, uint32_t generation);
