// SGMixDriver.h says what this does.
#include "SGMixDriver.h"
#include "SGMixEngine.h"
#include <math.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>

static const double kShyOfEnd = 1.2;     // seconds of a song's end left unread, so Spotify is asked before it is through
static const double kEarliestExit = 23;  // before its end: the ring holds no more than that and the next song's opening
static const double kMore = 3;           // of the opening beyond the mix's length: to a bar line, and the beat after it
static const double kToBar = 2;          // a mix may start this much later, and be longer, to go by whole bars
static const double kLand = 0.6;         // from asking for the next song until its first sound is found
static const double kReady = 0.7;        // to make the mix in, and a little more
static const double kLandWithin = 3;     // and no song has come: no mix
static const double kLandLate = 6;       // and named only after that, it was played up to: a song is never asked for so near its end
static const double kLeastLeft = 3.5;    // of the song's end from the mix on
static const double kEarly = 2.5;        // a song this much before the last one's end was picked, not played up to
static const double kSettle = 1.5;       // after a seek, until Spotify's clock is taken at its word
static const double kFromEnd = 150;      // before a song's end nothing is looked at
static const double kGapNear = 0.6;      // seconds from where Spotify says a song starts to its first sound, at most
static const double kJump = 1.5;         // Spotify's clock so far from where it should be has jumped
static const double kIdleTick = 1;       // with nothing to plan yet: whatever Spotify reports has a tick of its own (AutoMix.x)

enum { kIdle, kEnding, kTurning, kOpening, kBuilding, kArmed };

static SGMixHooks hooks;
static _Atomic double droppedAt;
static char said[96];

static struct {
    int stage;
    uint32_t generation;
    uint64_t song, after;    // the one Spotify names, and what follows it
    bool known;              // `start` is
    bool exact;              // and by the stream, not Spotify's clock: from the first reading ahead on
    double start, length;    // the stream frame it starts at, and its frames
    double zero;             // the one Spotify's clock counts it from, by what has been read: later, with some of it read by then
    double said, saidAt;     // Spotify's clock when last looked at; 0 for when, paused
    bool stood;              // it was paused since, or waited for sound
    bool kept;               // the lead it has on what is heard is
    double lag;              // seconds it was behind that when last logged
    uint64_t missed;         // the engine's
    const char *refused;     // why the song is not mixed into the next, as last logged
    double wait;             // seconds until there may be something to plan
    // The mix on its way.
    uint64_t from, to;
    double fromStart, exit, entry, turn, readTo, seconds;
    double last, first;      // where the ending song's sound ends, and where the next one starts
    bool asked;              // for `to`, and no song has been named since
    bool awaited;            // it has, and none of its sound has come
    double askedAt, heardThen;
} d;

static double inSeconds(double frames) { return frames / SGMixRate; }

__attribute__((format(printf, 1, 2))) static void say(const char *format, ...) {
    char line[400];
    va_list values;
    va_start(values, format);
    vsnprintf(line, sizeof line, format, values);
    va_end(values);
    hooks.says(line);
}

// ---- the clock

// The song a mix ends and the one it starts, by where they start in the stream.
static pthread_mutex_t placesLock = PTHREAD_MUTEX_INITIALIZER;
static struct { uint64_t song; double start; } places[2];
static double placedJumped;   // for the first, so its clock runs on through the mix; the second's is as it stands

static void placeSongs(uint64_t ending, double endingStart, uint64_t starting, double startingStart) {
    double jumped = SGMixJumped();
    pthread_mutex_lock(&placesLock);
    places[0].song = ending, places[0].start = endingStart, placedJumped = jumped;
    places[1].song = starting, places[1].start = startingStart;
    pthread_mutex_unlock(&placesLock);
}

static void placeNext(double start) {
    pthread_mutex_lock(&placesLock);
    places[1].start = start;
    pthread_mutex_unlock(&placesLock);
}

double SGMixDriverLead(uint64_t song, double position, double at, bool runs) {
    double start = 0, jumped = 0;
    int found = -1;
    pthread_mutex_lock(&placesLock);
    for (int i = 1; i >= 0 && song && found < 0; i--) {
        if (places[i].song == song) found = i, start = places[i].start, jumped = placedJumped;
    }
    pthread_mutex_unlock(&placesLock);
    if (found < 0) return SGMixLeadAt(at);
    double known = at, heard = SGMixHeardAt(&known, found ? SGMixJumped() : jumped);
    return position + (runs ? known - at : 0) - inSeconds(heard - start);
}

void SGMixDriverDrop(double now) {
    placeSongs(0, 0, 0, 0);
    atomic_store(&droppedAt, now);
    SGMixFlush();
}

double SGMixDriverDroppedAt(void) { return atomic_load(&droppedAt); }

// ---- what plays

void SGMixDriverSet(SGMixHooks given) { hooks = given; }

const char *SGMixDriverLast(void) { return said[0] ? said : NULL; }

bool SGMixDriverMixing(void) {
    return d.stage != kIdle && (SGMixRead().mixing || d.song == d.to);
}

static void rest(void) {
    if (d.stage != kIdle) hooks.holds(false);
    d.stage = kIdle;
    d.kept = false;
}

void SGMixDriverStandDown(const char *why) {
    if (d.stage == kIdle) return;
    SGMixStatus s = SGMixRead();
    say("no mix: %s (%.1f s before the song's end, %.1f s held)", why, inSeconds(d.last - (double)s.heard), inSeconds((double)(s.read - s.heard)));
    snprintf(said, sizeof said, "None: %s", why);
    SGMixStandDown();
    rest();
}

static void forget(void) {
    d.known = d.exact = d.asked = d.awaited = false;
    placeSongs(0, 0, 0, 0);
}

// So much of the stream was no sound of the song's, which goes on that much later in it.
static void goesOn(double later) {
    d.start += later, d.zero += later;
    d.kept = false;
    pthread_mutex_lock(&placesLock);
    places[0].start += later, places[1].start += later;
    pthread_mutex_unlock(&placesLock);
}

// All that was held is over and Spotify had nothing.
static void takeMissed(SGMixStatus s) {
    double more = (double)(s.missed - d.missed);
    d.missed = s.missed;
    if (!more) return;
    SGMixDriverStandDown("Spotify's sound stopped coming");
    goesOn(more);
}

// Where the song starts in the stream, by Spotify's clock and where reading was when it was set.
static double zeroOf(const SGMixReport *r, double now) {
    double at = r->stamp > 0 && !r->paused ? fmin(now, r->stamp) : now, read = SGMixReadAt(&at);
    return read - (r->position - (now - at)) * SGMixRate;
}

static bool ahead(SGMixStatus s) { return s.read != s.heard || s.unsure; }

// Where Spotify's clock should be by now, had nothing changed; and whether that is the song's end.
static double runOn(double now) { return d.said + (d.saidAt ? now - d.saidAt : 0); }
static bool over(double now) { return runOn(now) > inSeconds(d.length) - kEarly; }

// Spotify's clock runs on from where it was, or stands while it waits for sound; after that, and after a pause, it comes
// back at the sound handed over since it named the song. Else it has jumped where nothing here saw it asked to, by a
// seek from another device, say, or the song starts over.
static void watchClock(const SGMixReport *r, SGMixStatus s, double now) {
    double off = r->position - runOn(now), zero = zeroOf(r, now);
    if (d.stood && !r->paused && !ahead(s) && d.stage == kIdle) {
        // With nothing held there may have been sound missing that was not counted, and it says how much.
        goesOn(zero - d.zero);
    } else if ((off < kJump && r->position > d.said - kJump) || fabs(zero - d.zero) < kJump * SGMixRate) {
        if (fabs(off) > 0.1) d.kept = false;
        double lag = inSeconds((double)s.heard - d.start) - r->position;
        if (r->paused || s.mixing || s.heard < d.start || now - s.renderedAt > 0.5 || fabs(lag - d.lag) < 0.5) return;
        d.lag = lag;
        say("Spotify's clock is %.2f s behind what is heard", lag);
    } else if (r->position < kJump && over(now)) {
        SGMixDriverStandDown("the song starts over");
        d.zero = zero;
        d.start += d.length;
        placeSongs(0, 0, d.song, d.start);
    } else {
        say("Spotify's clock jumped by %.2f s", off);
        SGMixDriverStandDown("the song jumped");
        if (ahead(s) || s.mixing) SGMixDriverDrop(now);
        forget();
    }
}

static void newSong(const SGMixReport *r, SGMixStatus s, double now) {
    double start = zeroOf(r, now), end = d.start + d.length;
    d.zero = start;
    if (d.asked && now - d.askedAt < kLandLate) {
        say("the next song came %.2f s after it was asked for", now - d.askedAt);
        if (r->song != d.to) SGMixDriverStandDown("Spotify passed over the next song");
        start = d.first = fmax(start, d.last);
        d.awaited = true;
        placeSongs(d.from, d.fromStart, r->song, start);
        if (d.stage == kTurning) {
            // No faster than it plays until there is sound: nothing yet and silence of the song's own look the same, and
            // so the silence is as long as Spotify's clock has it.
            d.readTo = d.first + d.entry + (d.seconds + kMore) * SGMixRate;
            SGMixLetGo();
            SGMixReadAhead((uint64_t)d.readTo, 1);
            d.stage = kOpening;
        }
    } else if (d.known && over(now) && (r->song == d.after || !d.after)) {
        if (d.stage != kIdle && !s.mixing) SGMixDriverStandDown("the next song came before it was asked for");
        // Played up to: it starts where the last one ends, or here with too much of that never given.
        if (d.exact && start + s.unsure > end - kEarly * SGMixRate) start = end;
        if (d.exact) placeSongs(0, 0, r->song, start);
    } else {
        if (d.stage != kIdle && !s.mixing) SGMixDriverStandDown("another song was played");
        // Picked: the song before it is not heard out.
        if (d.known && ahead(s)) {
            SGMixDriverDrop(now);
            d.generation = SGMixRead().generation;
            rest();
        }
        forget();
    }
    d.asked = d.kept = false;
    d.lag = 0;
    d.refused = NULL;
    d.song = r->song;
    d.start = start;
    d.length = r->duration * SGMixRate;
    d.known = true;
}

void SGMixDriverReport(const SGMixReport *r, double now) {
    SGMixStatus s = SGMixRead();
    if (s.generation != d.generation) {   // a seek or a skip: nothing planned stands
        d.generation = s.generation;
        SGMixStandDown();   // what was asked for as it came
        rest();
        forget();
    }
    takeMissed(s);
    if (r->paused || r->loading) d.stood = true;
    if (!r->song || r->loading || !(r->position >= 0) || !s.renderedAt) return;
    // Until a seek or a skip lands, Spotify still says where it was.
    double dropped = atomic_load(&droppedAt);
    if (r->stamp > 0 && r->stamp < dropped && now - dropped < 5) return;
    if (r->song != d.song) newSong(r, s, now);
    else if (d.exact) watchClock(r, s, now);
    if (!d.exact && !r->paused) {
        d.start = d.zero = zeroOf(r, now);
        d.known = true;
    }
    d.said = r->position;
    d.saidAt = r->paused ? 0 : now;
    d.stood = r->paused;
}

// ---- the plan

// A little is read as fast as it comes, for how fast that is (SGMixStatus's `pace`).
static void probe(SGMixStatus s, double last) {
    double to = (double)s.read + 4 * SGMixRate;
    if (to > last) return;
    d.exact = true;
    SGMixReadAhead((uint64_t)to, SGMixFastest);
}

static void refuse(const char *why, SGMixStatus s) {
    if (why == d.refused) return;
    d.refused = why;
    say("not mixed: %s (%.1f s before the song's end; %.1f times as fast as it plays, %.0f ms at once)", why,
        inSeconds(d.start + d.length - (double)s.heard), s.pace, s.frames * 1000.0 / SGMixRate);
}

static void plan(const SGMixReport *r, SGMixStatus s, double now) {
    double heard = (double)s.heard, end = d.start + d.length, last = end - kShyOfEnd * SGMixRate;
    if (s.mixing) return;
    d.wait = kIdleTick;
    if (!(last - heard < kFromEnd * SGMixRate)) return;
    if (r->sound || r->songs) { refuse(r->sound ? r->sound : r->songs, s); return; }
    d.wait = 0;
    SGMixAbout ending = hooks.about(r->song), starting = hooks.about(r->next);
    if (now - atomic_load(&droppedAt) < kSettle || r->position < kSettle) return;
    if (!s.pace) { probe(s, last); return; }
    double pace = 1 + 0.85 * (fmax(1.1, s.pace) - 1);   // counted on for less, so that all is there in time
    double entry = starting.getsGoing, seconds = SGMixLength(ending.tempo, starting.tempo, r->seconds);
    double exit = r->duration - kShyOfEnd - seconds - kToBar;
    if (ending.windsDown > 0) exit = fmin(exit, ending.windsDown);
    exit = fmax(exit, r->duration - kEarliestExit + entry);
    double bar = hooks.bar(r->song, exit);
    if (bar >= 0) exit = bar;
    exit = d.start + exit * SGMixRate;
    double lead = (kLand + (entry + seconds + kMore) / pace + kReady) * SGMixRate, turn = exit - lead;
    // The rest of the song is read from where it is all there two seconds before the turn, or as Spotify's clock, which
    // may be far ahead, comes to its end.
    double there = heard + fmax(0, last - (double)s.read) / pace;
    d.wait = fmin(kIdleTick, fmin(inSeconds(turn - there) - 2, r->duration - kShyOfEnd - 1.5 - r->position));
    if (d.wait > 0) return;
    // Come upon late, by a seek near the end: a later, shorter mix.
    turn = fmax(turn, there + 0.3 * SGMixRate);
    exit = fmax(exit, turn + lead);
    if (last - exit < kLeastLeft * SGMixRate) {
        if (s.pace < 2) probe(s, last);   // too slow for one, unless it was slow only then
        refuse("too little of the song is left to read ahead", s);
        return;
    }
    d.exact = true;
    d.from = r->song;
    d.to = r->next;
    d.fromStart = d.start;
    d.exit = exit;
    d.entry = entry * SGMixRate;
    d.turn = turn;
    d.last = last;
    d.first = end;
    d.seconds = seconds;
    d.stage = kEnding;
    placeSongs(d.from, d.fromStart, d.to, d.first);
    SGMixReadAhead((uint64_t)last, pace);
    say("planned: the next song in %.1f s, the mix %.1f s before the end (Spotify's analysis: %.1f BPM, next %.1f), %.1f s of its opening left out; %.1f times as fast as it plays, %.0f ms at once",
        inSeconds(turn - heard), inSeconds(end - exit), ending.tempo, starting.tempo, entry, s.pace, s.frames * 1000.0 / SGMixRate);
}

static void askForNext(SGMixStatus s, double now) {
    double heard = (double)s.heard;
    // What is not here once the next song is asked for is never heard, so without all of the end it is not.
    if (s.read + s.unsure + 0.05 * SGMixRate < d.last) {
        if (heard > d.turn + SGMixRate) SGMixDriverStandDown("Spotify had not loaded enough ahead");
        return;
    }
    d.askedAt = now;
    d.heardThen = heard;
    // What comes from here on is the song fading out, read no faster than it would play so that Spotify is not hurried.
    d.last = (double)s.read;
    d.asked = true;
    d.stage = kTurning;
    SGMixAwait();
    SGMixReadAhead(s.read + SGMixRate, 1);
    hooks.holds(true);
    say("asked for the next song, %.1f s of this one held", inSeconds((double)s.read - heard));
    hooks.skip();
}

// The first sound of the song asked for. A skip leaves a gap, and what comes back after it is the song's first frame;
// with silence of its own at the start there is nothing to tell the two apart, and Spotify's clock says.
static void firstSound(SGMixStatus s, double now) {
    if (s.resumed >= d.last && fabs((double)s.resumed - d.first) <= kGapNear * SGMixRate) {
        d.readTo += (double)s.resumed - d.first;
        d.first = d.start = (double)s.resumed;
        placeNext(d.first);
    } else if (s.read == s.heard) {
        // The last song is over and this one has not come. When it does, Spotify's clock is right.
        SGMixDriverDrop(now);
    } else if (s.read <= d.first + kGapNear * SGMixRate) return;
    d.awaited = false;
    if (d.stage == kOpening) SGMixReadAhead((uint64_t)d.readTo, SGMixFastest);
}

static void opening(SGMixStatus s) {
    double heard = (double)s.heard, read = (double)s.read;
    bool all = read >= d.readTo - 0.05 * SGMixRate, enough = heard > d.exit - 0.6 * SGMixRate && read > d.first + d.entry + 5 * SGMixRate;
    if (!all && !enough) {
        if (heard > d.last - kLeastLeft * SGMixRate) SGMixDriverStandDown("the next song did not come in time");
        return;
    }
    SGMixAbout ending = hooks.about(d.from), starting = hooks.about(d.to);
    double barOut = hooks.bar(d.from, inSeconds(d.exit - d.fromStart)), barIn = hooks.bar(d.to, inSeconds(d.entry));
    SGMixAsk ask = {
        .left = SGMixRingLeft(), .right = SGMixRingRight(),
        .earliest = s.heard + SGMixRate / 2, .exit = (uint64_t)d.exit,
        .last = (uint64_t)d.last, .first = (uint64_t)d.first, .end = s.read,
        .entry = (uint32_t)d.entry, .seconds = d.seconds, .tempoOut = ending.tempo, .tempoIn = starting.tempo,
        .barOut = barOut >= 0 ? (uint64_t)fmax(1, d.fromStart + barOut * SGMixRate) : 0,
        .barIn = barIn >= 0 ? (uint64_t)(d.first + barIn * SGMixRate) : 0,
    };
    d.stage = kBuilding;
    hooks.build(&ask, s.generation);
}

void SGMixDriverMade(const SGMixMade *made, uint32_t generation) {
    if (d.stage != kBuilding || d.generation != generation) return;
    if (!made) { SGMixDriverStandDown("there was no room for one"); return; }
    if (!SGMixArm(made->out, made->in, made->frames, generation)) { SGMixDriverStandDown("it was made too late"); return; }
    d.stage = kArmed;
    double seconds = inSeconds(made->frames);
    if (made->matched) snprintf(said, sizeof said, "%.0f s on the beat, %.0f to %.0f BPM", seconds, made->tempoOut, made->tempoIn);
    else snprintf(said, sizeof said, "%.0f s, plain", seconds);
    say("made: %s, in %.1f s, heard %.1f and %.1f BPM, the next song from %.1f s in", said, inSeconds((double)made->out - (double)SGMixRead().heard),
        made->tempoOut, made->tempoIn, inSeconds((double)made->in - d.first));
}

// Spotify's clock has run since it named the song, what is heard only since the mix. What it is ahead by stays held, so
// that by its clock's end of the song it has handed all of it over. Nothing following, it may stop there: then not.
static void keepLead(const SGMixReport *r, SGMixStatus s) {
    if (!d.exact || (d.kept && r->next)) return;
    d.kept = r->next;
    double lead = d.start + r->position * SGMixRate - (double)s.heard;
    SGMixKeep(lead > 0 && r->next ? (uint64_t)lead : 0);
}

double SGMixDriverTick(const SGMixReport *r, double now) {
    SGMixStatus s = SGMixRead();
    if (!r->playing || r->paused || now - s.renderedAt > 1) {
        // Gone to another device, and not just off a pause: what is held would play first when it comes back.
        if (r->playing && !r->paused && !r->loading && now - fmax(s.renderedAt, d.saidAt) > 3 && (ahead(s) || d.exact)) {
            SGMixDriverDrop(now);
            forget();
        }
        return d.stage == kIdle ? kIdleTick : 0.25;
    }
    SGMixDriverReport(r, now);
    s = SGMixRead();
    if (d.known && r->song == d.song) {
        d.after = r->next;
        d.length = r->duration * SGMixRate;
    }
    if (d.awaited) firstSound(s, now);
    if (d.stage != kIdle && r->sound && !s.mixing) SGMixDriverStandDown(r->sound);
    d.wait = 0;
    switch (d.stage) {
        case kIdle:
            SGMixReadAhead(0, 0);
            // A new song still loading is not taken yet, and what follows it does not follow this one.
            if (!d.known || r->loading || r->song != d.song) break;
            keepLead(r, s);
            if (!d.asked) plan(r, s, now);
            break;
        case kEnding:
            if (r->song != d.from) break;
            if (r->songs) SGMixDriverStandDown(r->songs);
            else if (r->next != d.to) SGMixDriverStandDown("the queue changed");
            // After a pause Spotify's clock is at the sound handed over: at the end already, it would go on by itself.
            else if (s.heard >= d.turn || r->position > r->duration - kShyOfEnd - 0.2) askForNext(s, now);
            break;
        case kTurning:
            if (s.heard > d.heardThen + kLandWithin * SGMixRate) SGMixDriverStandDown("Spotify did not change the song");
            break;
        case kOpening:
            opening(s);
            break;
        case kBuilding:
            break;
        case kArmed:
            if (!s.armed && !s.mixing) rest();
            break;
    }
    return d.stage == kIdle ? fmax(0.25, d.wait) : d.stage == kArmed ? 0.25 : 0.05;
}
