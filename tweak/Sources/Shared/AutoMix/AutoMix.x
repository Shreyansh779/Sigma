// When to mix (AutoMix.h). A quarter-second timer watches the song playing. Some seconds before it winds down the rest
// of it is read ahead, then the start of the next song, whose first frame Spotify's own report of the new track
// places; the mix is made off the main thread and armed. Everything is measured in the engine's stream of frames, so
// Spotify's clock is read only where a song starts.
//
// Threading: main thread, but for the render and Spotify's commands.
#import <AudioToolbox/AudioToolbox.h>
#import <stdatomic.h>
#import "Core/SGCore.h"
#import "Shared/Player/PipelineSource.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SleepTimer.h"
#import "Shared/Player/SpeedPitch.h"
#import "Shared/Sing/Sing.h"
#import "AutoMix.h"
#import "SGMixAnalysis.h"
#import "SGMixBuild.h"
#import "SGMixEngine.h"

static const double kEndRead = 14;       // seconds before the mix the song's own end is read ahead
static const double kNextRead = 5;       // and the next song's start, as late as may be: Spotify names it then
static const double kNextSeconds = 14;   // of the next song, enough to hear its beat
static const double kShyOfEnd = 1.5;     // the first of the two stops this short of the change
static const double kEarliestExit = 23;  // the ring holds no more than this and the rest
static const double kSpare = 1.5;        // seconds to make the mix in
static const double kBoundaryOff = 2.5;  // read to this short of its end, a song has been played up to
static const double kCrossfade = 12;     // Spotify's longest: the next in the queue may come this early
static const double kSettle = 1.5;       // seconds after a seek until Spotify's clock is taken at its word
static const double kLeastLeft = 6;      // of the song from the mix on: a plain blend and a second
static const double kShortestSong = 60, kShortestNext = 45;

typedef NS_ENUM(NSInteger, Stage) { StageIdle, StageReading, StageBuilding, StageArmed };

static atomic_bool sg_runs;
static _Atomic double sg_flushedAt;
static NSString *sg_last;

BOOL SGAutoMixRuns(void) { return atomic_load(&sg_runs); }
double SGAutoMixLeadAt(CFAbsoluteTime at) { return atomic_load(&sg_runs) ? SGMixLeadAt(at) : 0; }
CFAbsoluteTime SGAutoMixFlushedAt(void) { return atomic_load(&sg_flushedAt); }
NSString *SGAutoMixLast(void) { return sg_last; }

#pragma mark - the render

typedef struct { SGPipelineSourcePull pull; void *context; } Source;

static int32_t pullSource(void *context, uint32_t frames, float *left, float *right, uint32_t *got) {
    Source *source = context;
    struct { AudioBufferList list; AudioBuffer more; } buffers;
    buffers.list.mNumberBuffers = 2;
    for (UInt32 b = 0; b < 2; b++) buffers.list.mBuffers[b] = (AudioBuffer){1, frames * (UInt32)sizeof(float), b ? right : left};
    UInt32 sounding = 0;
    OSStatus status = source->pull(source->context, frames, &buffers.list, &sounding);
    *got = status == noErr ? sounding : 0;
    return status;
}

static OSStatus renderMix(UInt32 frames, AudioBufferList *data, SGPipelineSourcePull pull, void *context, UInt32 *sounding) {
    if (data->mNumberBuffers != 2) return pull(context, frames, data, sounding);
    Source source = {pull, context};
    uint32_t got = 0;
    OSStatus status = SGMixRender(frames, data->mBuffers[0].mData, data->mBuffers[1].mData, &got, pullSource, &source, CFAbsoluteTimeGetCurrent());
    if (sounding) *sounding = got;
    return status;
}

#pragma mark - what plays

static Stage sg_stage;
static uint32_t sg_generation;
static NSString *sg_track, *sg_next;
static BOOL sg_known;            // sg_start is
static double sg_start;          // the stream frame the song Spotify reports starts at
static double sg_boundary;       // the next song's, predicted until Spotify reports it
static BOOL sg_crossed;          // it has
static double sg_exit, sg_entry, sg_readTo;   // stream frames, but for the entry: frames into the next song
static NSString *sg_upNext;      // what follows the song Spotify reports, as last seen
static double sg_end;            // and the stream frame that song ends at
static NSString *sg_from;        // the song that ends
static double sg_fromStart;      // and where it started

// What is held is of a song Spotify is leaving.
static void drop(void) {
    if (!atomic_load(&sg_runs)) return;
    atomic_store(&sg_flushedAt, CFAbsoluteTimeGetCurrent());
    SGMixFlush();
}

static void standDown(NSString *why) {
    if (sg_stage == StageIdle) return;
    SGMixStatus status = SGMixRead();
    SGLog(@"automix: no mix: %@ (%.1f s before the song's end, read to %.1f s past it)", why,
          (sg_boundary - (double)status.heard) / SGMixRate, ((double)status.read - sg_boundary) / SGMixRate);
    sg_last = [@"None: " stringByAppendingString:why];
    SGMixStandDown();
    sg_stage = StageIdle;
}

static SPTPlayerTrack *nextTrack(SPTPlayerState *state) {
    id future = [state respondsToSelector:@selector(future)] ? state.future : nil;
    id next = [future isKindOfClass:NSArray.class] ? [(NSArray *)future firstObject] : nil;
    return [next isKindOfClass:NSClassFromString(@"SPTPlayerTrack")] ? next : nil;
}

static BOOL isSong(NSString *uri) {
    return [uri hasPrefix:@"spotify:track:"] || [uri hasPrefix:@"spotify:local:"];
}

static NSString *metadata(SPTPlayerTrack *track, NSString *key) {
    id value = [track.metadata isKindOfClass:NSDictionary.class] ? track.metadata[key] : nil;
    return [value isKindOfClass:NSString.class] ? value : nil;
}

// Why the sound cannot be mixed whatever the songs; nil when it can.
static NSString *soundRefuses(void) {
    if (SGSingOn() || SGSingHeldLead() > 0) return @"Karaoke is on";
    if (SGPlayerSpeed() != 1) return @"the speed is not 1x";
    return nil;
}

// Why the song playing is not mixed into the one after it; nil when it is.
static NSString *songsRefuse(SPTPlayerState *state) {
    SPTPlayerTrack *next = nextTrack(state);
    NSString *uri = SGURIString(next.URI), *current = SGURIString(state.track.URI);
    if (!isSong(current) || !isSong(uri)) return @"no song follows";
    if (state.options.repeatingTrack || [uri isEqualToString:current]) return @"the song repeats";
    if (state.duration < kShortestSong) return @"the song is short";
    double length = metadata(next, @"duration").doubleValue / 1000;
    if (length > 0 && length < kShortestNext) return @"the next song is short";
    SGSleepTimerMode timer = SGSleepTimerCurrentMode();
    if (timer == SGSleepTimerEndOfTrack || timer == SGSleepTimerEndOfAlbum) return @"the sleep timer ends here";
    if ([state respondsToSelector:@selector(sleepTimer)] && state.sleepTimer.type == 2) return @"the sleep timer ends here";
    NSString *album = metadata(state.track, @"album_uri");
    if (!state.options.shufflingContext && album && [album isEqualToString:metadata(next, @"album_uri")]) return @"the album plays in order";
    return nil;
}

// The stream frame the song `state` reports starts at. A new track is reported while reading runs ahead, so its place
// is taken where reading was when the report was made.
static double startOf(SPTPlayerState *state) {
    double now = CFAbsoluteTimeGetCurrent(), position = SGSingSourcePosition(state), at = now;
    NSDate *stamp = [state respondsToSelector:@selector(timestamp)] ? state.timestamp : nil;
    if ([stamp isKindOfClass:NSDate.class] && !state.isPaused) {
        at = fmin(now, stamp.timeIntervalSinceReferenceDate);
        position -= now - at;
    }
    return SGMixReadAt(at) - position * SGMixRate;
}

static void takeReport(SPTPlayerState *state) {
    SGMixStatus status = SGMixRead();
    if (status.generation != sg_generation) {   // a seek or a skip: nothing planned stands
        sg_generation = status.generation;
        SGMixStandDown();   // what was asked for as it came
        sg_stage = StageIdle;
        sg_known = NO;
    }
    NSString *track = SGURIString(state.track.URI);
    if (!track || state.isLoading || !(SGSingSourcePosition(state) >= 0) || !status.renderedAt) return;
    // Until a seek or a skip lands, Spotify still reports where it was.
    CFAbsoluteTime flushed = SGAutoMixFlushedAt();
    NSDate *stamp = [state respondsToSelector:@selector(timestamp)] ? state.timestamp : nil;
    if ([stamp isKindOfClass:NSDate.class] && stamp.timeIntervalSinceReferenceDate < flushed && CFAbsoluteTimeGetCurrent() - flushed < 5) return;
    if (![track isEqualToString:sg_track]) {
        // Made somewhere in the burst of one render, so its middle is taken.
        double start = startOf(state) - (status.read != status.heard ? status.burst / 2.0 : 0);
        // A report half a second late is 3 s of the stream while reading runs at 6x, so where it seems to start says
        // little: a song read to its end has been played up to, whatever comes next.
        double off = (start - sg_end) / SGMixRate;
        BOOL readOut = sg_known && (double)status.read >= sg_end - kBoundaryOff * SGMixRate;
        // The song waited for is taken by its name, as Retrine does: a skip to it has dropped the plan already.
        BOOL awaited = sg_stage == StageReading && !sg_crossed && [track isEqualToString:sg_next];
        BOOL reached = awaited || readOut || ([track isEqualToString:sg_upNext] && fabs(off) < kCrossfade);
        if (sg_stage != StageIdle || (sg_known && status.read != status.heard))
            SGLog(@"automix: new track %.2f s off the last one's end, %.1f s ahead of what plays: %@", off,
                  ((double)status.read - (double)status.heard) / SGMixRate, reached ? @"played up to" : @"picked");
        if (awaited) {
            if (off < -kBoundaryOff) standDown(@"the next song came early, is Spotify's Crossfade on?");
            else {
                sg_crossed = YES;
                start = fmin(start, sg_boundary);   // late is the report, not the song
                sg_boundary = start;
            }
        } else if (sg_stage != StageIdle && !status.mixing) standDown(reached ? @"another song came next" : @"another song was played");
        if (!reached && sg_known && status.read != status.heard) {
            // Picked, not played up to: the song before it is not heard out.
            drop();
            sg_generation = SGMixRead().generation;
            sg_stage = StageIdle;
        }
        sg_track = track;
        sg_start = start;
        sg_end = start + state.duration * SGMixRate;
        sg_known = YES;
        return;
    }
    // With nothing held Spotify's clock is the stream's; ahead of it, the start found before stands.
    if ((sg_known && status.read != status.heard) || state.isPaused) return;
    double start = startOf(state);
    if (sg_stage == StageReading && fabs(start - sg_start) > 0.3 * SGMixRate) standDown(@"the song jumped");
    sg_start = start;
    sg_known = YES;
}

#pragma mark - the plan

static void plan(SPTPlayerState *state, SGMixStatus status) {
    double heard = (double)status.heard, end = sg_start + state.duration * SGMixRate;
    if (!sg_known || end - heard > 90 * SGMixRate || CFAbsoluteTimeGetCurrent() - SGAutoMixFlushedAt() < kSettle) return;
    if (songsRefuse(state) || soundRefuses()) return;
    NSString *next = SGURIString(nextTrack(state).URI);
    SGMixAnalysisRequest(sg_track);
    SGMixAnalysisRequest(next);
    SGMixAnalysis *ending = SGMixAnalysisOf(sg_track), *starting = SGMixAnalysisOf(next);
    double entry = starting.getsGoing, seconds = SGAutoMixSeconds();
    double exit = state.duration - seconds - 1;
    if (ending.windsDown > 0) exit = fmin(exit, ending.windsDown);
    exit = sg_start + fmax(exit, state.duration - kEarliestExit + entry) * SGMixRate;
    double nextRead = (kNextRead + entry / 5) * SGMixRate;
    if (heard < exit - kEndRead * SGMixRate) return;
    // Come upon late, by a seek near the end: a later, shorter mix.
    exit = fmax(exit, heard + nextRead);
    if (end - exit < kLeastLeft * SGMixRate) return;
    sg_from = sg_track;
    sg_fromStart = sg_start;
    sg_next = next;
    sg_exit = exit;
    sg_entry = entry * SGMixRate;
    sg_boundary = end;
    sg_crossed = NO;
    sg_readTo = end + sg_entry + fmax(kNextSeconds, seconds + 4) * SGMixRate;
    SGMixReadAhead(0, status.heard, (uint64_t)(end - kShyOfEnd * SGMixRate));
    SGMixReadAhead(1, (uint64_t)(exit - nextRead), (uint64_t)sg_readTo);
    sg_stage = StageReading;
    SGLog(@"automix: planned: mix %.1f s before the end (analysis: %@, next %@), %.1f s of the next song's opening left out",
          (end - exit) / SGMixRate, ending ? @"yes" : @"no", starting ? @"yes" : @"no", entry);
}

static uint64_t barFrame(SGMixAnalysis *analysis, double start, double near) {
    double bar = analysis ? [analysis barNear:(near - start) / SGMixRate] : -1;
    return bar >= 0 ? (uint64_t)fmax(1, start + bar * SGMixRate) : 0;
}

static void build(SGMixStatus status) {
    SGMixAnalysis *ending = SGMixAnalysisOf(sg_from), *starting = SGMixAnalysisOf(sg_next);
    SGMixAsk ask = {
        .left = SGMixRingLeft(), .right = SGMixRingRight(),
        .earliest = status.heard + (uint64_t)(kSpare * SGMixRate), .exit = (uint64_t)sg_exit,
        .boundary = (uint64_t)sg_boundary, .end = status.read, .entry = (uint32_t)sg_entry, .seconds = SGAutoMixSeconds(),
        .tempoOut = ending.tempo, .tempoIn = starting.tempo,
        .barOut = barFrame(ending, sg_fromStart, sg_exit), .barIn = barFrame(starting, sg_boundary, sg_boundary + sg_entry),
    };
    uint32_t generation = status.generation;
    sg_stage = StageBuilding;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
        SGMixMade made;
        BOOL built = SGMixBuild(&ask, SGMixBufferLeft(), SGMixBufferRight(), &made);
        double took = CFAbsoluteTimeGetCurrent() - began;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (sg_stage != StageBuilding || sg_generation != generation) return;
            if (!built) { standDown(@"there was no room for one"); return; }
            if (!SGMixArm(made.out, made.in, made.frames, generation)) { standDown(@"it was made too late"); return; }
            sg_stage = StageArmed;
            double seconds = made.frames / (double)SGMixRate;
            sg_last = made.matched ? [NSString stringWithFormat:@"%.0f s on the beat, %.0f to %.0f BPM", seconds, made.tempoOut, made.tempoIn]
                                   : [NSString stringWithFormat:@"%.0f s, plain", seconds];
            SGLog(@"automix: made in %.2f s: %@, speed %.4f, in %.1f s, heard %.1f and %.1f BPM (Spotify says %.1f and %.1f)", took, sg_last, made.speed,
                  ((double)made.out - (double)SGMixRead().heard) / SGMixRate, made.tempoOut, made.tempoIn, ask.tempoOut, ask.tempoIn);
        });
    });
}

NSString *const SGAutoMixMixingNotification = @"spotifyglass.automix.mixing";
static BOOL sg_mixing;

BOOL SGAutoMixMixing(void) { return sg_mixing; }

static void setMixing(BOOL mixing) {
    if (mixing == sg_mixing) return;
    sg_mixing = mixing;
    [NSNotificationCenter.defaultCenter postNotificationName:SGAutoMixMixingNotification object:nil];
}

static NSTimer *sg_timer;

static void tick(void) {
    SPTPlayerState *state = SGPlayerState();
    if (!SGHidden(SGKeyAutoMix)) {
        standDown(@"it was switched off");
        setMixing(NO);
        [sg_timer invalidate];
        sg_timer = nil;
        return;
    }
    if (!atomic_load(&sg_runs)) {
        if (!SGMixMake()) { SGLogOnce(@"automix: no memory for its buffers"); return; }
        atomic_store(&sg_runs, true);
        SGPipelineSetMixRenderer(renderMix);
        SGPipelineSourceEnsureInstalled();
    }
    // Paused, or playing on another device, nothing renders and everything waits as it is.
    SGMixStatus status = SGMixRead();
    // A skip while paused leaves the engine as it was until it next renders, but the stage goes at once.
    setMixing(status.mixing && sg_stage == StageArmed);
    if (!state.isPlaying || state.isPaused || CFAbsoluteTimeGetCurrent() - status.renderedAt > 1) {
        // Gone to another device: what is held would play first when it comes back.
        BOOL away = state.isPlaying && !state.isPaused && !state.isLoading && CFAbsoluteTimeGetCurrent() - status.renderedAt > 3;
        if (away && status.read != status.heard) drop();
        return;
    }
    takeReport(state);
    status = SGMixRead();
    if (sg_known && [SGURIString(state.track.URI) isEqualToString:sg_track]) {
        sg_upNext = SGURIString(nextTrack(state).URI);
        sg_end = sg_start + state.duration * SGMixRate;
    }
    double heard = (double)status.heard, read = (double)status.read;
    NSString *refused = soundRefuses();
    if (sg_stage != StageIdle && refused && !status.mixing) { standDown(refused); return; }
    switch (sg_stage) {
        case StageIdle:
            if ([SGURIString(state.track.URI) isEqualToString:sg_track]) plan(state, status);
            break;
        case StageReading:
            // A new track still loading is not taken yet, and its queue is not this song's.
            if (!sg_crossed && [SGURIString(state.track.URI) isEqualToString:sg_track]) {
                NSString *why = songsRefuse(state);
                if (!why && ![SGURIString(nextTrack(state).URI) isEqualToString:sg_next]) why = @"the queue changed";
                if (why) { standDown(why); break; }
            }
            if (heard > sg_boundary - 3.5 * SGMixRate) standDown(read < sg_boundary ? @"Spotify had not loaded enough ahead" : @"the next song did not come in time");
            // All of it, or enough when the mix is due.
            else if (sg_crossed && (read >= sg_readTo - 0.1 * SGMixRate || (heard > sg_exit - 2.5 * SGMixRate && read > sg_boundary + sg_entry + 6 * SGMixRate)))
                build(status);
            break;
        case StageBuilding:
            break;
        case StageArmed:
            if (!status.armed && !status.mixing) sg_stage = StageIdle;
            break;
    }
}

@interface SGAutoMixWatcher : NSObject <SGPlayerStateObserver>
@end
@implementation SGAutoMixWatcher
- (void)playerStateDidChange:(SPTPlayerState *)state {}
- (void)playerStateDidReport:(SPTPlayerState *)state {
    if (atomic_load(&sg_runs)) takeReport(state);
    if (sg_timer || !SGHidden(SGKeyAutoMix)) return;
    sg_timer = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) { tick(); }];
    [NSRunLoop.mainRunLoop addTimer:sg_timer forMode:NSRunLoopCommonModes];
}
@end

// The four every seek, skip and stop ends in (Shared/Sing/Sing.x).
%hook SPTEsperantoPlayer
- (id)seekTo:(double)position relative:(long long)relative options:(id)options creatorTimestampPositionMs:(double)creator {
    drop();
    return %orig;
}
- (id)skipToNextTrackWithOptions:(id)options track:(id)track loggingParams:(id)params {
    drop();
    return %orig;
}
- (id)skipToPreviousTrackWithOptions:(id)options track:(id)track loggingParams:(id)params {
    drop();
    return %orig;
}
- (id)stop {
    drop();
    return %orig;
}
%end

%ctor {
    %init;
    dispatch_async(dispatch_get_main_queue(), ^{
        static SGAutoMixWatcher *watcher;
        watcher = [SGAutoMixWatcher new];
        SGAddPlayerStateObserver(watcher);
    });
}
