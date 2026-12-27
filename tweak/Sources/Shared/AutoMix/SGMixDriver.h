// When to mix (AutoMix.h). Some seconds before a song winds down the rest of it is read ahead and held. Then Spotify is
// asked for its next song, as its own Next button does, so the title, the cover and the clock change the way they always
// do; the end held plays on over that, the new song's opening is read, the mix is made off this thread and armed.
//
// Everything is measured in the engine's stream of frames (SGMixEngine.h). Spotify's clock is read only for a song
// reached with nothing held; from the first reading ahead on, the stream itself says where each starts (`exact`), until a
// seek, a skip or a pick.
//
// How early reading starts goes by how fast Spotify gives its sound (SGMixStatus's `pace`), so with the screen off, where
// iOS plays more at once and that is slower, a song's title comes longer before its mix.
//
// Plain C, so harness/automix runs it against a stand-in for Spotify. Threading: main thread, but for
// SGMixDriverDrop, SGMixDriverDroppedAt and SGMixDriverLead, which any may call.
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include "SGMixBuild.h"

// What Spotify says of its player, now.
typedef struct {
    uint64_t song, next;     // a number for each, 0 for none
    double position;         // seconds into the song by Spotify's own clock, run on to now; less than 0 for none
    double stamp;            // when it said so, by the clock `now` is of; 0 where that is not known
    double duration;
    bool playing, paused, loading;
    const char *sound;       // why nothing is mixed now whatever the songs, NULL when it is
    const char *songs;       // why this song is not mixed into the next, NULL when it is
    double seconds;          // the length of mix asked for
} SGMixReport;

// Spotify's analysis of a song, 0 where it has none.
typedef struct { double tempo, windsDown, getsGoing; } SGMixAbout;

typedef struct {
    void (*skip)(void);      // asks Spotify for its next song
    // Sound of a song Spotify has left is playing, so its output is not to be interrupted.
    void (*holds)(bool);
    SGMixAbout (*about)(uint64_t song);
    double (*bar)(uint64_t song, double near);   // the start of the bar nearest, both in seconds; -1 for none
    // Makes the mix off this thread, then gives it to SGMixDriverMade.
    void (*build)(const SGMixAsk *ask, uint32_t generation);
    void (*says)(const char *line);
} SGMixHooks;

void SGMixDriverSet(SGMixHooks hooks);
// As Spotify reports, and on every tick while it plays. A tick answers in how many seconds the next is wanted.
void SGMixDriverReport(const SGMixReport *report, double now);
double SGMixDriverTick(const SGMixReport *report, double now);
void SGMixDriverMade(const SGMixMade *made, uint32_t generation);   // NULL when there was no room for one
void SGMixDriverStandDown(const char *why);

// A seek, a skip or a stop that is not the driver's own: what is held is of a song Spotify is leaving.
void SGMixDriverDrop(double now);
double SGMixDriverDroppedAt(void);
// How far Spotify's clock is ahead of what is heard, in seconds, for a report of `song` at `position` made at `at`;
// `runs` while it is not paused.
double SGMixDriverLead(uint64_t song, double position, double at, bool runs);

// Whether the song Spotify names is on its way in, or two sound together.
bool SGMixDriverMixing(void);
// What the last mix was, or why there was none; NULL before the first.
const char *SGMixDriverLast(void);
