// AutoMix's read-ahead (AutoMix.h): Spotify's sound pulled ahead of what plays, and the finished mix (SGMixBuild.h)
// played in place of the end of one song and the start of the next. With no mix ready the sound held plays on as
// Spotify made it.
//
// Every frame pulled has an index, counted from launch: the stream. Spotify fills what it has not decoded yet with
// zeros and says nothing of it, so zeros read ahead are not counted until what follows tells whether they were the
// song's own silence: missing sound comes back at the start of a pull, a song's own anywhere.
//
// Plain C, so harness/automix runs it anywhere. Threading: SGMixRender on the render thread, SGMixFlush on any, the
// rest on the main thread.
#pragma once
#include <stdbool.h>
#include <stdint.h>

enum { SGMixRate = 44100, SGMixRing = 1 << 21, SGMixLongest = 13 * SGMixRate,   // the ring holds 47 s
       SGMixFastest = 5 };   // reading ahead, times what plays: Spotify has 5450 frames ready at once (9.2.6), 5.8 renders of 941

// Fills up to `frames` and says how many in `got`: fewer when Spotify has no more. Without `got` all of them are
// wanted now, silence too. 0 for no error.
typedef int32_t (*SGMixPull)(void *context, uint32_t frames, float *left, float *right, uint32_t *got);

// Makes the buffers, once; NO without the memory. Until then nothing below does anything.
bool SGMixMake(void);
int32_t SGMixRender(uint32_t frames, float *left, float *right, uint32_t *got, SGMixPull pull, void *context, double now);

// Reads ahead up to stream frame `to`, at `pace` times what plays; 0 for no further than what is kept.
void SGMixReadAhead(uint64_t to, double pace);
// No more reading ahead and no mix: what is held plays on, and the lead drains to what is kept.
void SGMixStandDown(void);
// The lead not to drain, in frames; 0, the start, for none. A flush ends it.
void SGMixKeep(uint64_t frames);
// Another song is to come: zeros read after the last sound are let go.
void SGMixLetGo(void);
// The same, and the next sound to come back after missing is to be told (SGMixStatus's `resumed`).
void SGMixAwait(void);
// Drops what is held: Spotify seeks, skips or stops.
void SGMixFlush(void);

typedef struct {
    uint64_t heard, read;    // the stream frame playing next, and the next one to be pulled
    uint64_t unsure;         // zeros read after that, silence or missing
    uint64_t resumed;        // where the sound came back since SGMixAwait, 0 until it has
    uint64_t missed;         // frames counted in all of it that were no song's: nothing was held, and nothing came
    uint32_t generation;     // counts the flushes
    bool armed, mixing;
    double renderedAt;       // the last render's `now`, 0 before the first
    uint32_t frames;         // that it played
    double pace;             // times what plays, as fast as Spotify gives its sound; 0 until read ahead at SGMixFastest
} SGMixStatus;
SGMixStatus SGMixRead(void);
// How far Spotify's clock runs ahead of what is heard, in seconds, for a report it made at `at`.
double SGMixLeadAt(double at);
// The stream frame pulled next at `at`, which is moved up to the oldest the engine remembers.
double SGMixReadAt(double *at);
// The stream frame heard at `at`, moved up the same, and out of a pause to the first sound after it. `jumped` is what the
// mixes so far have jumped over, from SGMixJumped: as it was before a mix, the last song runs on as if there were none.
double SGMixHeardAt(double *at, double jumped);
double SGMixJumped(void);

// The ring, for SGMixBuild: frame i is at i & (SGMixRing - 1).
const float *SGMixRingLeft(void), *SGMixRingRight(void);
// Where the next mix is written. Only while neither armed nor mixing.
float *SGMixBufferLeft(void), *SGMixBufferRight(void);
// Plays the first `frames` of the buffer from stream frame `out` on, then the stream from `in` + `frames`.
bool SGMixArm(uint64_t out, uint64_t in, uint32_t frames, uint32_t generation);
