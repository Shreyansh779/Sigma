// Spotify's side of AutoMix (AutoMix.h), for SGMixDriver, which decides when to mix: what plays and what follows, the
// next song asked for, Spotify's analysis, the render, and the seeks and skips that are not AutoMix's.
//
// Threading: main thread, but for the render, Spotify's commands and SGAutoMixLeadOf.
#import <AudioToolbox/AudioToolbox.h>
#import <MediaPlayer/MediaPlayer.h>
#import <objc/message.h>
#import <stdatomic.h>
#import "Core/SGCore.h"
#import "Shared/ArtistBlock/ArtistBlock.h"
#import "Shared/Audio/SGAudioPipeline.h"
#import "Shared/Player/PipelineSource.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SleepTimer.h"
#import "Shared/Player/SpeedPitch.h"
#import "Shared/Sing/Sing.h"
#import "Shared/SpotifyPrefs/SpotifyPrefs.h"
#import "AutoMix.h"
#import "SGMixAnalysis.h"
#import "SGMixBuild.h"
#import "SGMixDriver.h"
#import "SGMixEngine.h"

static const double kShortestSong = 60, kShortestNext = 45;

static atomic_bool sg_runs;

BOOL SGAutoMixRuns(void) { return atomic_load(&sg_runs); }
CFAbsoluteTime SGAutoMixFlushedAt(void) { return SGMixDriverDroppedAt(); }

NSString *SGAutoMixLast(void) {
    const char *last = SGMixDriverLast();
    return last ? @(last) : nil;
}

double SGAutoMixLeadOf(NSString *track, double position, CFAbsoluteTime at, BOOL runs) {
    return atomic_load(&sg_runs) ? SGMixDriverLead(track.hash, position, at, runs) : 0;
}

#pragma mark - the render

typedef struct { SGPipelineSourcePull pull; void *context; } Source;

static int32_t pullSource(void *context, uint32_t frames, float *left, float *right, uint32_t *got) {
    Source *source = context;
    struct { AudioBufferList list; AudioBuffer more; } buffers;
    buffers.list.mNumberBuffers = 2;
    for (UInt32 b = 0; b < 2; b++) buffers.list.mBuffers[b] = (AudioBuffer){1, frames * (UInt32)sizeof(float), b ? right : left};
    UInt32 sounding = 0;
    OSStatus status = source->pull(source->context, frames, &buffers.list, got ? &sounding : NULL);
    if (got) *got = status == noErr ? sounding : 0;
    return status;
}

static OSStatus renderMix(UInt32 frames, AudioBufferList *data, SGPipelineSourcePull pull, void *context, UInt32 *sounding) {
    if (data->mNumberBuffers != 2) return pull(context, frames, data, sounding);
    Source source = {pull, context};
    uint32_t got = 0;
    OSStatus status = SGMixRender(frames, data->mBuffers[0].mData, data->mBuffers[1].mData, sounding ? &got : NULL, pullSource, &source, CFAbsoluteTimeGetCurrent());
    if (sounding) *sounding = got;
    return status;
}

#pragma mark - what plays

static NSMutableDictionary<NSNumber *, NSString *> *sg_uris;   // by the number the driver has for each
static __weak SPTPreferences *sg_preferences;
static BOOL sg_crossfades;

static uint64_t numberOf(NSString *uri) {
    if (uri) sg_uris[@(uri.hash)] = uri;
    return uri.hash;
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

// Why the sound cannot be mixed whatever the songs; NULL when it can.
static const char *soundRefuses(void) {
    if (SGSingOn() || SGSingHeldLead() > 0) return "Karaoke is on";
    if (SGPlayerSpeed() != 1) return "the speed is not 1x";
    if (sg_crossfades) return "Spotify's own Crossfade is on";
    return NULL;
}

// Free without the spoof has only so many skips an hour.
static BOOL skipsUsedUp(SPTPlayerState *state) {
    id restrictions = [state respondsToSelector:@selector(restrictions)] ? ((id (*)(id, SEL))objc_msgSend)(state, @selector(restrictions)) : nil;
    SEL name = @selector(disallowSkippingToNextTrack);
    return [restrictions respondsToSelector:name] && ((BOOL (*)(id, SEL))objc_msgSend)(restrictions, name);
}

// Why the song playing is not mixed into the one after it; NULL when it is.
static const char *songsRefuse(SPTPlayerState *state) {
    SPTPlayerTrack *next = nextTrack(state);
    NSString *uri = SGURIString(next.URI), *current = SGURIString(state.track.URI);
    if (!isSong(current) || !isSong(uri)) return "no song follows";
    if (state.options.repeatingTrack || [uri isEqualToString:current]) return "the song repeats";
    if (!(state.duration >= kShortestSong)) return "the song is short";
    double length = metadata(next, @"duration").doubleValue / 1000;
    if (length > 0 && length < kShortestNext) return "the next song is short";
    if (SGFlag(SGKeyArtistBlock, NO) && SGBlockedArtistOf(next)) return "the next song is by a blocked artist";
    SGSleepTimerMode timer = SGSleepTimerCurrentMode();
    if (timer == SGSleepTimerEndOfTrack || timer == SGSleepTimerEndOfAlbum) return "the sleep timer ends here";
    if ([state respondsToSelector:@selector(sleepTimer)] && state.sleepTimer.type == 2) return "the sleep timer ends here";
    NSString *album = metadata(state.track, @"album_uri");
    if (!state.options.shufflingContext && album && [album isEqualToString:metadata(next, @"album_uri")]) return "the album plays in order";
    if (skipsUsedUp(state)) return "Spotify allows no skip now";
    return NULL;
}

static SGMixReport reportOf(SPTPlayerState *state) {
    NSDate *stamp = [state respondsToSelector:@selector(timestamp)] ? state.timestamp : nil;
    return (SGMixReport){
        .song = numberOf(SGURIString(state.track.URI)), .next = numberOf(SGURIString(nextTrack(state).URI)),
        .position = SGSingSourcePosition(state),
        .stamp = [stamp isKindOfClass:NSDate.class] ? stamp.timeIntervalSinceReferenceDate : 0,
        .duration = state.duration,
        .playing = state.isPlaying, .paused = state.isPaused, .loading = state.isLoading,
        .sound = soundRefuses(), .songs = songsRefuse(state), .seconds = SGAutoMixSeconds(),
    };
}

#pragma mark - what the driver asks

static _Thread_local bool sg_asking;   // the skip is AutoMix's own

static void skip(void) {
    id<SPTPlayer> player = SGPlayer();
    sg_asking = true;
    if ([(id)player respondsToSelector:@selector(skipToNextTrackWithOptions:)]) [player skipToNextTrackWithOptions:nil];
    sg_asking = false;
}

static void holds(bool on) { SGAudioPipelineHoldSteady(on); }

static SGMixAbout about(uint64_t song) {
    NSString *uri = sg_uris[@(song)];
    SGMixAnalysisRequest(uri);
    SGMixAnalysis *analysis = SGMixAnalysisOf(uri);
    return (SGMixAbout){analysis.tempo, analysis.windsDown, analysis.getsGoing};
}

static double bar(uint64_t song, double near) {
    SGMixAnalysis *analysis = SGMixAnalysisOf(sg_uris[@(song)]);
    return analysis ? [analysis barNear:near] : -1;
}

static void build(const SGMixAsk *ask, uint32_t generation) {
    SGMixAsk asked = *ask;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
        SGMixMade made;
        BOOL built = SGMixBuild(&asked, SGMixBufferLeft(), SGMixBufferRight(), &made);
        double took = CFAbsoluteTimeGetCurrent() - began;
        dispatch_async(dispatch_get_main_queue(), ^{
            SGLog(@"automix: %.2f s to make it", took);
            SGMixDriverMade(built ? &made : NULL, generation);
        });
    });
}

static void says(const char *line) { SGLog(@"automix: %s", line); }

#pragma mark - the watch

NSString *const SGAutoMixMixingNotification = @"spotifyglass.automix.mixing";
static BOOL sg_mixing;

BOOL SGAutoMixMixing(void) { return sg_mixing; }

static void setMixing(BOOL mixing) {
    if (mixing == sg_mixing) return;
    sg_mixing = mixing;
    [NSNotificationCenter.defaultCenter postNotificationName:SGAutoMixMixingNotification object:nil];
}

// The lock screen runs its clock on from the last time it was given. Spotify gives it a new song's as the title
// changes, seconds before that song is heard, so it is given again once it is.
static void retime(void) {
    MPNowPlayingInfoCenter *center = MPNowPlayingInfoCenter.defaultCenter;
    NSMutableDictionary *info = [center.nowPlayingInfo mutableCopy];
    if (!info[MPNowPlayingInfoPropertyElapsedPlaybackTime]) return;
    info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(SGPlayerState().position);   // what is heard (Shared/Sing/Sing.x)
    center.nowPlayingInfo = info;
}

static dispatch_source_t sg_timer;

static void arm(double seconds) {
    dispatch_source_set_timer(sg_timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), DISPATCH_TIME_FOREVER,
                              (seconds < 1 ? 10 : 100) * NSEC_PER_MSEC);
}

static void tick(void) {
    if (!SGHidden(SGKeyAutoMix)) {
        SGMixDriverStandDown("it was switched off");
        SGMixKeep(0);
        setMixing(NO);
        dispatch_source_cancel(sg_timer);
        sg_timer = nil;
        return;
    }
    if (!atomic_load(&sg_runs)) {
        if (!SGMixMake()) { SGLogOnce(@"automix: no memory for its buffers"); arm(1); return; }
        SGMixDriverSet((SGMixHooks){skip, holds, about, bar, build, says});
        atomic_store(&sg_runs, true);
        SGPipelineSetMixRenderer(renderMix);
        SGPipelineSourceEnsureInstalled();
    }
    SGMixReport report = reportOf(SGPlayerState());
    double next = SGMixDriverTick(&report, CFAbsoluteTimeGetCurrent());
    static BOOL waited;
    BOOL waits = SGPlayerState().position <= 0;
    arm(waits ? MIN(next, 0.25) : next);
    if (waited && !waits) retime();
    waited = waits;
    setMixing(SGMixDriverMixing());
}

@interface SGAutoMixWatcher : NSObject <SGPlayerStateObserver>
@end
@implementation SGAutoMixWatcher
- (void)playerStateDidChange:(SPTPlayerState *)state {
    sg_crossfades = sg_preferences.audioCrossfade && sg_preferences.audioCrossfadeTime > 0;
}
- (void)playerStateDidReport:(SPTPlayerState *)state {
    if (atomic_load(&sg_runs)) {
        SGMixReport report = reportOf(state);
        SGMixDriverReport(&report, CFAbsoluteTimeGetCurrent());
        if (sg_timer) arm(0.05);
    }
    if (sg_timer || !SGHidden(SGKeyAutoMix)) return;
    // Strict, as the main run loop's timers are throttled while the screen is off. Every tick arms the next.
    sg_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(sg_timer, ^{ tick(); });
    arm(0.25);
    dispatch_resume(sg_timer);
}
@end

static void drop(void) {
    if (atomic_load(&sg_runs) && !sg_asking) SGMixDriverDrop(CFAbsoluteTimeGetCurrent());
}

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

// Spotify's settings, kept as it makes them (Shared/Lossless/LosslessQuality.x does too).
%hook _TtC31Preferences_CorePreferencesImpl28SPTPreferencesImplementation
- (id)initWithScheduler:(id)scheduler {
    id made = %orig;
    sg_preferences = made;
    return made;
}
%end

%ctor {
    sg_uris = [NSMutableDictionary dictionary];
    %init;
    dispatch_async(dispatch_get_main_queue(), ^{
        static SGAutoMixWatcher *watcher;
        watcher = [SGAutoMixWatcher new];
        SGAddPlayerStateObserver(watcher);
    });
}
