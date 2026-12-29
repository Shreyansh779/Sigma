// When AutoMix mixes (SGMixDriver), run whole against a stand-in for Spotify 9.2.6 as phone logs and its binary show it:
//
//   - it has about 5450 frames ready at once and refills them some 8 times as fast as they play; what it has not ready it
//     gives as zeros, and says nothing of it;
//   - it reports on a change, not as it plays, and its clock is the time since: a song is named when the last one's
//     length is up, whatever has been read of it. After a pause it comes back at the sound handed over;
//   - a skip lands 0.03 to 0.12 s after it is asked for: the song fades, what is ready is dropped, and the next one starts
//     after a gap of zeros. A song it has not handed over whole by its clock's end is cut (assumed: not seen).
//
// Each song's right side holds the number of every frame, too quiet to hear, so what is heard says where it is from.
#include "song.h"
#include "../../tweak/Sources/Shared/AutoMix/SGMixDriver.h"
#include <stdarg.h>
#include <stdio.h>
#include <string.h>

static int failures;
static bool loud;
#define CHECK(ok, ...) do { bool good = (ok); if (!good) failures++; if (!good || loud) { printf("  %s ", good ? "ok  " : "FAIL"); printf(__VA_ARGS__); printf("\n"); } } while (0)

// ---- the songs

enum { kSongs = 6 };
typedef struct { float *sound; uint32_t frames, silent, ends; double said; SGMixAbout about; double first; } Song;
static Song songs[kSongs];
static const float kPlace = 0x1p-42f;
enum { kSpan = 70 * SGMixRate };   // no song is longer: all their places fit in what a float counts to

static float placeOf(int song, uint32_t frame) { return (song & 1 ? -kPlace : kPlace) * (float)(song / 2 * kSpan + frame + 1); }

// `seconds` long, `quiet` of them before it gets going, nothing at all for its first `silent` and its last `gone`.
static void compose(int n, double seconds, double tempo, double quiet, double silent, double gone) {
    Song *s = &songs[n];
    free(s->sound);
    s->frames = (uint32_t)(seconds * SGMixRate);
    s->sound = malloc(s->frames * sizeof(float));
    s->first = 0.2 + 0.1 * n;
    song(s->sound, seconds, tempo, s->first, 200 + 23 * n, true, n % 2);
    for (uint32_t i = 0; i < quiet * SGMixRate; i++) s->sound[i] *= 0.05f;
    s->silent = (uint32_t)(silent * SGMixRate), s->ends = s->frames - (uint32_t)(gone * SGMixRate);
    s->said = round(seconds * 1000) / 1000;
    s->about = (SGMixAbout){tempo, 0, quiet};
}

// ---- Spotify

typedef struct {
    double lands, gap;          // a skip's time to land, and from there to the next song's first frame
    double most, refill;        // frames ready at once, and how fast they are, times what plays
    bool ignores;               // it takes a skip and does nothing
    bool cuts;                  // a song not handed over whole by its clock's end
    bool albums;                // every song is of one album played in order
    bool repeats;               // it is on repeat one
    int passes;                 // one skip in so many passes over the next song, which it cannot play; 0 for none
    int swapAt;                 // the queue changes: song `swapAt` + 1 is left out
    int stalls;                 // of this song, from `stallsAt` seconds in on, nothing comes for `quits` seconds
    double stallsAt, quits;
    bool tells;                 // it says it is loading meanwhile, and stops its clock
    double late;                // it names the song it skipped to this much after it landed, less than 0 before
    double tick;                // iOS runs the driver's timer no more often than this, in seconds
    double wakes;               // after a pause its sound comes this much after its clock runs, which stays that far off
    bool hides;                 // it does not say what follows
    uint32_t frames;            // of a render
    // What cannot be told from the sound: the clock and the place after a mix may be this much further off, in seconds,
    // and a song that has to end early is heard fading out.
    double slack;
    uint32_t fades;
} World;
static const World kPhone = {.lands = 0.08, .gap = 0.07, .most = 5450, .refill = 8, .cuts = true, .swapAt = -1, .stalls = -1, .frames = 941};
static World w;

static double now, ends;
static int decoding, named;
static uint32_t at;
static double ready, clockAt, clockFrom, landsAt, flowsAt, stalledTo, askedAt;
static double handedFrom, tellsAt, rendersAt;
static double cut;              // seconds of songs it never handed over
static uint64_t handed;         // of the song since `handedFrom` seconds in
static bool paused, landing, loading;
static int seekTo;

static bool again, repeated;    // the song on repeat has been handed over whole, and its start after it; it has been named again

static int after(int song) { return w.repeats ? song : song + 1 + (song == w.swapAt) < kSongs ? song + 1 + (song == w.swapAt) : -1; }

static int32_t pull(void *context, uint32_t frames, float *left, float *right, uint32_t *got) {
    if (rand() % 3 == 0 && now >= flowsAt && now >= stalledTo) ready = fmin(w.most, ready + rand() % 400);   // its decoder is at work meanwhile
    for (uint32_t i = 0; i < frames; i++) {
        left[i] = right[i] = 0;
        if (ready < 1 || decoding < 0) continue;
        const Song *s = &songs[decoding];
        float fade = landing ? (float)fmax(0, 1 - (now - askedAt) / w.lands) : 1;
        bool nothing = at < s->silent || at >= s->ends;
        left[i] = nothing ? 0 : s->sound[at] * fade;
        right[i] = nothing ? 0 : fade < 1 ? kPlace / 2 : placeOf(decoding, at);   // fading, it is of no song
        ready--, handed++;
        if (w.stalls == decoding && at == (uint32_t)(w.stallsAt * SGMixRate)) stalledTo = now + w.quits, ready = 0, w.stalls = -1;
        if (++at == s->frames) decoding = after(decoding), at = 0, again = w.repeats;
    }
    if (got) *got = frames;
    return 0;
}

static double clockNow(void) { return paused || loading ? clockAt : clockAt + now - clockFrom; }

static SGMixReport said(void) {
    int next = w.hides ? -1 : after(named);
    return (SGMixReport){.song = named + 1, .next = next < 0 ? 0 : next + 1, .position = clockNow(), .stamp = clockFrom, .duration = songs[named].said,
                         .playing = true, .paused = paused, .loading = loading, .songs = next < 0 ? "no song follows" : w.repeats ? "the song repeats" : w.albums ? "the album plays in order" : NULL,
                         .seconds = 8};
}

static double nextTick;

static void report(void) {
    SGMixReport r = said();
    SGMixDriverReport(&r, now);
    nextTick = fmin(nextTick, now + 0.05);   // AutoMix.x does
}

typedef struct { int song; double at, heard; } Naming;   // when it was named, and how much had been played by then
static Naming namings[32];
static int namingCount;
static uint64_t heardCount;

static void name(int song, double position, double stamp) {
    if (song != named || !namingCount) namings[namingCount++] = (Naming){song, now, heardCount / (double)SGMixRate};
    named = song;
    clockAt = position;
    clockFrom = stamp;
    report();
}

static double watchFrom;   // what is heard and the clock say nothing until a seek or a skip of the listener's is over

static void skipTo(int song, double position) {
    askedAt = now;
    landing = true;
    landsAt = now + w.lands;
    tellsAt = landsAt + w.late;
    seekTo = song;
    ends = position;
}

static void core(void) {
    if (tellsAt && now >= tellsAt) {
        double stamp = fmin(now, landsAt);
        tellsAt = 0;
        name(seekTo, ends, stamp);
    }
    if (landing && now >= landsAt) {
        landing = false;
        decoding = seekTo;
        at = (uint32_t)(ends * SGMixRate);
        ready = 0;
        flowsAt = now + w.gap;
        handedFrom = ends, handed = 0;
    }
    if (landing || tellsAt) return;
    if (w.tells && loading != (now < stalledTo || now < flowsAt)) {
        clockAt = handedFrom + handed / (double)SGMixRate, clockFrom = now, loading = !loading;
        report();
    }
    if (!paused && !loading && clockNow() >= songs[named].said && after(named) >= 0) {
        if (w.cuts && decoding == named && !again && songs[named].frames - at > 0.2 * SGMixRate) {
            cut += (songs[named].frames - at) / (double)SGMixRate;
            decoding = after(named), at = 0, ready = 0;
        }
        handedFrom = 0, handed = 0, again = false, repeated = w.repeats;
        name(after(named), 0, now);
    }
}

// ---- what is heard

static float *heardLeft, *heardRight;
enum { kMost = 600 * SGMixRate };
typedef struct { uint64_t from; SGMixMade made; double first; } Mix;
static Mix mixes[8];
static int mixCount;

static bool frameOf(float right, int *song, uint32_t *frame) {
    float number = fabsf(right) / kPlace;
    if (number < 1 || number > 0x1p24f || number != floorf(number)) return false;
    *song = (uint32_t)(number - 1) / kSpan * 2 + (right < 0), *frame = (uint32_t)(number - 1) % kSpan;
    return true;
}

// ---- the driver's side

static SGMixMade made;
static bool built, building;
static double builtAt, first;
static uint32_t builtFor;
static double takes = 0.15;

static int asks;
static void skip(void) {
    asks++;
    if (w.ignores) return;
    int next = after(named), then = next < 0 ? -1 : after(next);
    skipTo(then >= 0 && w.passes && rand() % w.passes == 0 ? then : next, 0);
}
static bool holding;
static void holds(bool on) { holding = on; }
static bool analysed = true;
static SGMixAbout about(uint64_t song) { return analysed && song ? songs[song - 1].about : (SGMixAbout){0}; }
static double bar(uint64_t song, double near) {
    const Song *s = &songs[song - 1];
    double length = 240 / s->about.tempo;
    return analysed ? s->first + fmax(0, round((near - s->first) / length)) * length : -1;
}
static void build(const SGMixAsk *ask, uint32_t generation) {
    built = SGMixBuild(ask, SGMixBufferLeft(), SGMixBufferRight(), &made);
    first = (double)ask->first;
    building = true, builtAt = now + takes, builtFor = generation;
}
static void says(const char *line) { if (loud) printf("  %8.2f %s\n", now, line); }

// ---- running

static double worstClock;
static bool clockWatched = true;

// The player's own reading of the clock (Shared/Sing/Sing.x), against what is heard.
static void watchClock(void) {
    if (!heardCount || paused || loading || now < fmax(watchFrom, rendersAt) || SGMixRead().mixing) return;
    double shown = fmax(0, clockNow() - SGMixDriverLead(named + 1, clockAt, clockFrom, !paused));
    int side;
    uint32_t frame;
    if (!frameOf(heardRight[heardCount - 1], &side, &frame)) return;
    // Named and not heard yet, a song waits at its start; heard and not named, the last one is at its end.
    double into = frame / (double)SGMixRate - clockNow();   // on repeat one the last time round may be heard still, or the next already
    double real = repeated && side == named && into > 30 ? 0 : w.repeats && side == named && into < -30 ? fmax(shown, songs[named].said) : side == named ? (frame + 1) / (double)SGMixRate : side == after(named) ? fmax(shown, songs[named].said) : 0;
    double off = fabs(shown - real);
    if (off > worstClock) worstClock = off;
    if (off > 0.2 && loud) printf("  %8.2f clock shows %.2f s, %.2f s is heard\n", now, shown, real);
}

static void run(double seconds) {
    double until = now + seconds, step = w.frames / (double)SGMixRate;
    bool wasMixing = SGMixRead().mixing;
    while (now < until && decoding >= 0) {   // to the last song's end at most
        now += step;
        core();
        if (now >= flowsAt && now >= stalledTo) ready = fmin(w.most, ready + w.refill * w.frames);
        if (building && now >= builtAt) {
            building = false;
            SGMixDriverMade(built ? &made : NULL, builtFor);
        }
        if (!paused && now >= rendersAt) {
            uint32_t got;
            uint64_t heard = SGMixRead().heard;
            bool armed = SGMixRead().armed;
            SGMixRender(w.frames, heardLeft + heardCount, heardRight + heardCount, &got, pull, NULL, now);
            bool mixing = SGMixRead().mixing;
            if (armed && mixing && !wasMixing) mixes[mixCount++] = (Mix){heardCount + made.out - heard, made, first};
            wasMixing = mixing;
            heardCount += w.frames;
        }
        if (now >= nextTick) {
            SGMixReport r = said();
            nextTick = now + fmax(w.tick, SGMixDriverTick(&r, now));
            if (clockWatched) watchClock();
        }
    }
}

static void start(const char *title, World world) {
    printf("-- %s\n", title);
    SGMixDriverDrop(now);
    w = world;
    memset(heardLeft, 0, kMost * sizeof(float)), memset(heardRight, 0, kMost * sizeof(float));
    heardCount = 0, namingCount = mixCount = asks = 0, worstClock = cut = 0;
    paused = landing = loading = building = again = repeated = false;
    clockWatched = true;
    decoding = 0, at = 0, ready = w.most;
    flowsAt = stalledTo = tellsAt = watchFrom = rendersAt = 0;
    handedFrom = 0, handed = 0;
    now += 6;   // the drop before is over
    name(0, 0, now);
}

static void does(const char *what) { if (loud) printf("  %8.2f the listener %s, %.1f s in by Spotify's clock\n", now, what, clockNow()); }
static void pause_(void) { does("pauses"), clockAt = clockNow(), clockFrom = now, paused = true, report(); }
static void resume(void) { does("resumes"), clockAt = handedFrom + handed / (double)SGMixRate, clockFrom = now, paused = false, rendersAt = now + w.wakes, report(); }
static void userGoes(int song, double position) {
    SGMixDriverDrop(now);
    skipTo(song, position);
    watchFrom = now + w.lands + fmax(w.late, 0) + w.gap + 0.5;
}
static void userSkips(void) { does("skips"), userGoes(after(named), 0); }
static void userSeeks(double position) { does("seeks"), userGoes(named, position); }

// Everything heard from `from` on, but for the mixes: each song runs on frame by frame, and a mix goes on where the next
// one's own sound does. Counts what is missing or not a song's.
typedef struct { uint64_t silent, jumps, strange; double longest; } Heard;
static Heard listen(uint64_t from, uint64_t to) {
    Heard h = {0};
    int song = -1;
    uint32_t last = 0;
    uint64_t gap = 0;
    for (uint64_t i = from; i < to; i++) {
        for (int m = 0; m < mixCount; m++) if (i == mixes[m].from) {
            i += mixes[m].made.frames;
            if (i >= to) return h;
            uint32_t frame;
            int side;
            double expected = mixes[m].made.in + mixes[m].made.frames - mixes[m].first;
            if (frameOf(heardRight[i], &side, &frame) && fabs(frame - expected) > (0.02 + w.slack) * SGMixRate) {
                h.jumps++;
                if (loud) printf("  after mix %d frame %u of the next song, %.0f by the driver\n", m, frame, expected);
            }
            song = -1;
        }
        int side;
        uint32_t frame;
        if (!heardLeft[i] && !heardRight[i]) {
            h.silent++, gap++;
            h.longest = fmax(h.longest, gap / (double)SGMixRate);
            if (loud && gap == 1) printf("  at %.4f s nothing\n", i / (double)SGMixRate);
            continue;
        }
        gap = 0;
        if (!frameOf(heardRight[i], &side, &frame)) { h.strange++, song = -1; continue; }
        // Whether it is the song that should follow, the title and the clock tell: they go by what Spotify plays.
        if (song >= 0 && !(side == song && frame == last + 1) && !(side >= song && !frame)) {
            h.jumps++;
            if (loud) printf("  at %.3f s from frame %u to %u of %s song\n", i / (double)SGMixRate, last, frame, side == song ? "the same" : "another");
        }
        song = side, last = frame;
    }
    return h;
}

// Seconds of heard time from the last song being named to a mix starting.
static double titleLead(int mix) {
    double lead = NAN;
    for (int i = 0; i < namingCount; i++) if (namings[i].heard * SGMixRate < mixes[mix].from) lead = mixes[mix].from / (double)SGMixRate - namings[i].heard;
    return lead;
}

// Every frame heard is the songs' own and in order, but for `silent` seconds, and the title and the clock go with it.
static void whole(int mixesWanted, double silent) {
    Heard h = listen(0, heardCount);
    CHECK(mixCount == mixesWanted, "%d mixes (%s)", mixCount, SGMixDriverLast() ?: "nothing said");
    CHECK(h.silent <= silent * SGMixRate && !h.jumps && h.strange <= w.fades, "what is heard is the songs, in order: %.2f s silent, %llu jumps, %llu frames of neither",
          h.silent / (double)SGMixRate, (unsigned long long)h.jumps, (unsigned long long)h.strange);
    // 3 s and a half, and as long again as it takes to read past a long quiet opening; longer where reading is slow.
    double most = 6 + w.tick + (w.most < 2 * w.frames ? 7 : 0);
    for (int m = 0; m < mixCount; m++) CHECK(titleLead(m) > 0 && titleLead(m) < most, "the title changes %.1f s before mix %d", titleLead(m), m);
    CHECK(worstClock < 0.04 + w.frames / (double)SGMixRate + w.slack + w.wakes, "the clock is within %.0f ms of what is heard", worstClock * 1000);
    CHECK(!holding, "Spotify's output is let go");
    CHECK(!cut, "%.1f s of songs never handed over", cut);
}

// Up to there in the song, which must be before its mix.
static void until(double position) { while (clockNow() < position) run(0.05); }
static void untilMixing(void) { for (int i = 0; i < 4000 && !SGMixRead().mixing; i++) run(0.02); }
static double heardSeconds(void) { return heardCount / (double)SGMixRate; }

static void composeAll(void) {
    const double tempos[kSongs] = {120, 112, 118, 86, 90, 100};
    for (int n = 0; n < kSongs; n++) compose(n, 62 + n, tempos[n], 0, 0, 0);
}

static double between(double least, double most) { return least + (most - least) * rand() / RAND_MAX; }

// A listener who pauses, seeks and skips when they like, on a Spotify of any timing.
static void anything(unsigned seed) {
    srand(seed);
    World world = kPhone;
    world.frames = (uint32_t[]){256, 471, 512, 941, 1024, 2048, 4096}[rand() % 7];
    world.lands = between(0.02, 0.5), world.gap = between(0, 0.4), world.late = between(-world.lands, 0.5);
    world.most = between(1.3 * world.frames, 6 * world.frames), world.refill = between(1.3, 10);
    world.slack = world.gap + fmax(0, -world.late) + world.frames / (double)SGMixRate;   // its clock starts as it names it
    world.tells = rand() % 2, world.tick = rand() % 3 ? 0 : between(0, 1), world.passes = 5, world.wakes = between(0, 0.5);
    analysed = rand() % 4;
    char title[160];
    snprintf(title, sizeof title, "anything %u: %u frames, lands in %.2f s, sounds %.2f s after, named %.2f s after, %.0f frames ready, %.1f times as fast%s", seed,
             world.frames, world.lands, world.gap, world.late, world.most, world.refill, world.tells ? ", tells" : "");
    start(title, world);
    Heard all = {0};
    uint64_t from = 0;
    for (int i = 0; i < 6 && after(named) >= 0; i++) {
        run(between(1, 60));
        int what = rand() % 5;
        if (what == 0) { pause_(); run(between(0.1, 9)); resume(); continue; }
        // With the start of the next song handed over already, that is heard, and so is a round's end still to come.
        if (what == 4 && (decoding != named || again || (w.repeats && clockNow() < 1))) continue;
        if (what == 4) { does(w.repeats ? "ends repeat one" : "sets repeat one"), w.repeats = !w.repeats, report(); continue; }
        if (what == 1 || (what == 3 && after(named) < 0)) continue;
        Heard h = listen(from, heardCount);
        all.silent += h.silent, all.jumps += h.jumps, all.strange += h.strange;
        double left = between(3, 30);
        if (what == 2) userSeeks(fmax(0, songs[named].said - left));
        else userSkips();
        run(world.lands + fmax(world.late, 0) + world.gap + 0.5);
        from = heardCount;
    }
    run(20);
    Heard h = listen(from, decoding < 0 ? heardCount - w.frames : heardCount);   // the last buffer is not full
    all.silent += h.silent, all.jumps += h.jumps, all.strange += h.strange;
    // A song whose mix was not made in time is heard to where it was left, and fades out there.
    double fades = fmax(0, asks - mixCount) * (w.lands * SGMixRate + 2 * w.frames);
    CHECK(!all.silent && !all.jumps && all.strange <= fades, "all that is heard is the songs, in order: %llu silent, %llu jumps, %llu of neither, %d mixes",
          (unsigned long long)all.silent, (unsigned long long)all.jumps, (unsigned long long)all.strange, mixCount);
    // Twice the late start: Spotify's own clock, shown while nothing is held, names a song that much early too.
    CHECK(worstClock < 0.04 + w.frames / (double)SGMixRate + w.slack + 2 * w.wakes, "the clock is within %.0f ms of what is heard", worstClock * 1000);
    analysed = true;
}

// Without a number everything set out below, and with one that many of `anything`, from the seed after it.
int main(int count, char **given) {
    int many = count > 1 ? atoi(given[1]) : 0;
    unsigned seed = count > 2 ? (unsigned)atoi(given[2]) : 0;
    loud = count > 3 || (count > 1 && !many);
    heardLeft = malloc(kMost * sizeof(float)), heardRight = malloc(kMost * sizeof(float));
    SGMixMake();
    SGMixDriverSet((SGMixHooks){skip, holds, about, bar, build, says});
    now = 1000;
    composeAll();
    if (many) {
        for (int i = 0; i < many; i++) anything(seed + i);
        printf("%s\n", failures ? "FAILED" : "all passed");
        return failures != 0;
    }

    start("four songs, three mixes", kPhone);
    run(200);
    whole(3, 0);
    CHECK(mixes[0].made.matched && mixes[1].made.matched && !mixes[2].made.matched, "on the beat where the tempos are near");

    analysed = false;
    start("the same without Spotify's analysis", kPhone);
    run(200);
    whole(3, 0);
    analysed = true;

    for (int i = 0; i < 2; i++) {
        World locked = kPhone;
        locked.frames = i ? 4096 : 3763;
        start(i ? "4096 frames at a time, and no more ready" : "3763 frames at a time, and no more ready", locked);
        run(200);
        whole(3, 0);
    }

    for (int i = 0; i < 4; i++) {
        World other = kPhone;
        other.frames = (uint32_t[]){256, 471, 1024, 4096}[i];
        other.lands = (double[]){0.03, 0.12, 0.05, 0.1}[i];
        other.gap = (double[]){0.02, 0.1, 0.3, 0}[i];
        other.most = i == 3 ? 24000 : 5450;
        char title[80];
        snprintf(title, sizeof title, "%u frames at a time, a skip lands in %.0f ms", other.frames, other.lands * 1000);
        start(title, other);
        run(150);
        whole(2, 0);
    }

    World world = kPhone;
    world.ignores = true;
    start("a skip that nothing comes of", world);
    run(100);
    whole(0, 0);

    world = kPhone, world.lands = 1.4;
    start("a skip that takes 1.4 s to land", world);
    run(88);
    whole(1, 0);

    world = kPhone, world.lands = 3.5, world.fades = 4 * SGMixRate;
    start("a skip that takes 3.5 s to land", world);
    run(100);
    whole(0, 0);

    for (int i = 0; i < 3; i++) {
        double left = (double[]){20, 13, 7}[i];
        char title[80];
        snprintf(title, sizeof title, "a seek to %.0f s before the end", left);
        start(title, kPhone);
        run(5);
        userSeeks(songs[0].said - left);
        run(1);
        uint64_t from = heardCount;
        run(45);
        Heard h = listen(from, heardCount);
        CHECK(mixCount == (left > 7), "%d mix (%s)", mixCount, SGMixDriverLast());
        CHECK(!h.silent && !h.jumps && !h.strange, "nothing lost after it: %llu, %llu, %llu", (unsigned long long)h.silent, (unsigned long long)h.jumps, (unsigned long long)h.strange);
        CHECK(worstClock < 0.2, "the clock is within %.0f ms", worstClock * 1000);
    }

    for (int i = 0; i < 4; i++) {
        World slow = kPhone;
        slow.wakes = 0.3;
        start((const char *[]){"paused while the end is read", "paused as the next song comes", "paused in the mix", "paused after it"}[i], slow);
        until(songs[0].said - 18);
        if (i) while (!named) run(0.02);
        if (i > 1) untilMixing();
        if (i > 1) run(i == 2 ? 3 : 20);
        pause_();
        run(7);
        resume();
        run(i < 3 ? 85 : 70);
        whole(2, 0);
    }

    for (int i = 0; i < 3; i++) {
        start((const char *[]){"skipped by hand as the next song comes", "skipped by hand in the mix", "sought in the new song in the mix"}[i], kPhone);
        until(songs[0].said - 18);
        while (!named) run(0.02);
        if (i) untilMixing(), run(2);
        i < 2 ? userSkips() : userSeeks(30);
        double asked = heardSeconds();
        run(0.5);
        uint64_t from = heardCount;
        mixCount = 0;
        run(10);
        Heard h = listen(from, heardCount);
        int side = 0;
        uint32_t frame = 0;
        frameOf(heardRight[heardCount - 1], &side, &frame);
        CHECK(side == (i < 2 ? 2 : 1) && frame / SGMixRate == (i < 2 ? 10 : 40), "it plays: song %d at %.1f s, %.1f s after", side, frame / (double)SGMixRate, heardSeconds() - asked);
        CHECK(!h.silent && !h.jumps && !h.strange && !mixCount, "with nothing of the mix left");
        CHECK(!SGMixDriverMixing(), "and no Mixing shown");
    }

    world = kPhone;
    start("the queue changes while the end is read", world);
    until(songs[0].said - 18);
    w.swapAt = 0;
    report();
    run(40);
    whole(1, 0);
    CHECK(namings[1].song == 2, "into the song that follows now");

    world = kPhone, world.stalls = 1, world.stallsAt = 0, world.quits = 1.5;
    start("the next song comes 1.5 s late", world);
    run(88);
    whole(1, 0);

    world = kPhone, world.tells = true, world.stalls = 1, world.stallsAt = 15, world.quits = 6;
    start("nothing comes for 6 s twice in a song mixed into, and Spotify says so", world);
    run(80);
    w.stalls = 1, w.stallsAt = 30;
    run(60);
    whole(2, 12.5);

    world.stalls = 0, world.stallsAt = 38, world.quits = 8;
    start("the same for 8 s just before the end is read", world);
    run(95);
    whole(1, 8.1);

    world = kPhone, world.stalls = 1, world.stallsAt = 0;
    world.quits = 25, world.tells = true, world.fades = 4000;
    start("the next song comes 25 s late", world);
    run(100);
    whole(0, 25);

    world = kPhone, world.stalls = 1, world.stallsAt = 3, world.quits = 1;
    start("the next song stops coming for a second while its start is read", world);
    run(88);
    whole(1, 0);

    world = kPhone, world.stalls = 0, world.stallsAt = 52, world.quits = 1;
    start("the end of a song stops coming for a second while it is read", world);
    run(88);
    whole(1, 0);

    compose(1, 63, 112, 9, 0, 0);
    start("nine quiet seconds left out", kPhone);
    run(88);
    whole(1, 0);
    CHECK(mixes[0].made.in > mixes[0].first + 8.5 * SGMixRate, "from %.1f s in", (mixes[0].made.in - mixes[0].first) / SGMixRate);

    compose(0, 62, 120, 0, 0, 2.5);
    compose(1, 63, 112, 0, 0.6, 0);
    world = kPhone, world.slack = world.gap;
    start("a song that ends and one that starts with nothing at all", world);
    run(88);
    whole(1, 0.7);
    composeAll();

    for (int i = 0; i < 4; i++) {
        world = kPhone;
        if (i == 0) world.late = -0.07;
        if (i == 1) world.late = 0.6;
        if (i == 2) world.tells = true, world.gap = 0.4;
        if (i == 3) world.tick = 1;
        start((const char *[]){"named before it lands", "named 0.6 s after it landed", "loading for 0.4 s first", "a timer that runs once a second"}[i], world);
        run(150);
        whole(2, 0);
    }

    world = kPhone;
    start("a mix, then an album in order, its next song not known at first", world);
    run(70);
    w.albums = w.hides = true;
    run(10);
    w.hides = false;
    run(110);
    whole(1, 0);

    for (int i = 0; i < 2; i++) {
        start(i ? "repeat one switched on while the end is read" : "a mix, then repeat one", kPhone);
        i ? until(songs[0].said - 16) : run(80);
        w.repeats = true;
        run(130);
        whole(!i, 0);
    }

    for (int i = 0; i < 4; i++) {
        start((const char *[]){"a seek from another device after a mix", "a seek from another device soon after one", "a seek from another device while the end is read",
                               "the next song picked from a list just before it is asked for"}[i], kPhone);
        if (i < 2) { untilMixing(); while (SGMixRead().mixing) run(0.1); run(i ? 0.2 : 15); }
        else until(songs[0].said - (i == 2 ? 16 : 15.5));
        skipTo(i < 3 ? named : after(named), i < 3 ? 20 : 0);   // nothing here is told
        run(1.5);
        watchFrom = now, worstClock = 0;
        uint64_t from = heardCount;
        run(20);
        Heard h = listen(from, heardCount);
        CHECK(!h.silent && !h.jumps && !h.strange, "nothing lost after it: %llu, %llu, %llu", (unsigned long long)h.silent, (unsigned long long)h.jumps, (unsigned long long)h.strange);
        CHECK(worstClock < 0.2, "the clock is within %.0f ms", worstClock * 1000);
    }

    world = kPhone, world.passes = 1, world.fades = 4 * world.frames;
    start("the next song cannot be played", world);
    run(100);
    whole(0, 0);

    for (unsigned i = 1; i <= 12; i++) anything(i);

    printf("%s\n", failures ? "FAILED" : "all passed");
    return failures != 0;
}
