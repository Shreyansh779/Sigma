// Player redesign: the Music app's queue, opened from the player's queue button in place of Spotify's own queue
// screen while Player > Controls > Apple Music queue is on (SGRKeyPlayerMusicQueue, read once at launch; off, the
// button stays Spotify's). A dark sheet over the player: the playing song's cover and title at the top, a row of
// toggles under them (shuffle, repeat and the sleep timer, each a capsule lit as the Music app lights one), then the
// songs to come under the headings the Music app gives them (Playing Next for songs queued by hand, Continue Playing
// for the album or playlist, Autoplaying similar music for autoplay), each with a grip that moves it among its
// section's songs, and History above them, out of sight until the list is pulled down. A tap skips ahead to a song to
// come, or plays a song of History again.
//
// Ported from Retrine's tweak/Sources/Redesigned/Player/PlayerQueue.m (https://github.com/oneulddu/Retrine,
// GPL-3.0, a fork of Vitrine), its Music app page only. Retrine's own note: "History adapted from the GPL-3 jadetheda
// and michaelmelita1 forks." Left out here: Retrine's sheet and two-column list, the AutoMix toggle and blend line
// (they lean on Retrine's AutoMix, which Sigma does not have), the AI DJ's queue, animated covers in the rows, the
// playing bars and the explicit badge. In Retrine the page sits in the player under the lyrics page's thumbnail; here
// the sheet draws its own cover and title in that room (SGRQueueHead).
//
// Spotify owns the queue: reads are -[SPTEsperantoPlayer fetchQueue:on:], a move is setQueue:options: on a copy of
// the queue it reported (sendMove), a pick skipToNextTrackWithOptions:track: or skipToPreviousTrackWithOptions:track:.
// Every one is a selector checked with respondsToSelector: before it is sent, all present in Spotify 9.2.6's binary
// (checked statically against its Objective-C metadata) and 9.1.90's (Retrine checked it there). Nothing is hooked.
//
// Threading: main thread only; Spotify delivers fetches on main.
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SleepTimer.h"
#import "Shared/LocalFiles/LocalFiles.h"
#import "Player.h"
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <objc/message.h>
#import <objc/runtime.h>

static const NSUInteger kMaxRows = 50;
static const NSUInteger kHistoryRows = 10;
// How long after a move a read of its revision may still be the queue before it: the post-drop read's second and
// refreshQueue's four second deadline. Past it the move is taken as rejected.
static const CFTimeInterval kSubmittedWait = 5;
// The sheet's side margin, the player's own (PlayerFooter.x's volume row).
static const CGFloat kSideMargin = 24;
// The Music app's queue in the player: its rows' cover (48 pt square) and corners, the room between the cover and the
// titles, and the room above and below each row (56 pt a row).
static const CGFloat kMusicCoverSide = 48, kMusicCoverRadius = 4, kMusicCoverGap = 12, kMusicRowPad = 4;
// Its headings: the title 16 pt under the heading's top and 15 over its bottom; with the line under it (what is
// playing from), the title 12 under the top, the line 1 under the title and 11 over the bottom. The title stops 10
// short of the buttons at the trailing end.
static const CGFloat kMusicHeadTop = 16, kMusicHeadBottom = 15;
static const CGFloat kMusicHeadTopWithLine = 12, kMusicHeadGap = 1, kMusicHeadBottomWithLine = 11, kMusicHeadActionGap = 10;
// Its toggles' row: 38 pt with 5 under them.
static const CGFloat kMusicControlsHeight = 38, kMusicControlsBelow = 5;
// Its message when nothing is to come: white at 0.45.
static const CGFloat kMusicEmptyAlpha = 0.45;

#pragma mark - the switch

BOOL SGRPlayerMusicQueueOn(void) {
    static BOOL on;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ on = SGRedesignedUI() && SGFlag(SGRKeyPlayerMusicQueue, NO); });
    return on;
}

#pragma mark - small helpers

// A text style's font at the size the reader picked, capped at `largest`.
static UIFont *cappedFont(UIFontTextStyle style, UIFontWeight weight, UIContentSizeCategory largest) {
    UIContentSizeCategory current = UIApplication.sharedApplication.preferredContentSizeCategory;
    if (largest && UIContentSizeCategoryCompareToCategory(current, largest) == NSOrderedDescending) current = largest;
    UITraitCollection *traits = [UITraitCollection traitCollectionWithPreferredContentSizeCategory:current];
    CGFloat size = [UIFont preferredFontForTextStyle:style compatibleWithTraitCollection:traits].pointSize;
    return [UIFont systemFontOfSize:size weight:weight];
}

// With tight leading, as the Music app's queue rows ask for theirs.
static UIFont *tightFont(UIFontTextStyle style) {
    UIFont *font = cappedFont(style, UIFontWeightRegular, UIContentSizeCategoryAccessibilityMedium);
    UIFontDescriptor *tight = [font.fontDescriptor fontDescriptorWithSymbolicTraits:font.fontDescriptor.symbolicTraits | UIFontDescriptorTraitTightLeading];
    return tight ? [UIFont fontWithDescriptor:tight size:0] : font;
}

static id queueValue(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

static BOOL metadataSays(SPTPlayerTrack *track, NSString *key) {
    NSDictionary *metadata = [track respondsToSelector:@selector(metadata)] ? track.metadata : nil;
    return [metadata isKindOfClass:NSDictionary.class] && [[metadata[key] description] isEqualToString:@"true"];
}

// Where a track to come comes from, the way Shared/Player/SleepTimer.m reads it: queued by hand, autoplay, or the
// album or playlist playing.
typedef NS_ENUM(NSInteger, SGRQueueSource) { SGRQueueSourceContext, SGRQueueSourceQueued, SGRQueueSourceAutoplay };
static SGRQueueSource sourceOf(SPTPlayerTrack *track) {
    NSString *provider = [track respondsToSelector:@selector(provider)] ? track.provider : nil;
    if (![provider isKindOfClass:NSString.class]) provider = nil;
    if ([provider isEqualToString:@"autoplay"] || metadataSays(track, @"autoplay.is_autoplay")) return SGRQueueSourceAutoplay;
    if ([provider isEqualToString:@"queue"] || metadataSays(track, @"is_queued")) return SGRQueueSourceQueued;
    return SGRQueueSourceContext;
}

// A track's cover for a row: the metadata's 300 px picture (a local file's stored cover on the phone).
static NSURL *coverURL(SPTPlayerTrack *track) {
    NSDictionary *metadata = [track respondsToSelector:@selector(metadata)] ? track.metadata : nil;
    if (![metadata isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *field in @[@"image_url", @"image_large_url", @"image_xlarge_url"]) {
        id value = metadata[field];
        if (![value isKindOfClass:NSString.class] || ![value length]) continue;
        NSString *local = SGLocalFileCoverInURL(value);
        if (local) return [NSURL fileURLWithPath:local];
        if ([value hasPrefix:@"https://"]) return [NSURL URLWithString:value];
        if ([value hasPrefix:@"spotify:image:"]) return [NSURL URLWithString:[@"https://i.scdn.co/image/" stringByAppendingString:[value substringFromIndex:14]]];
    }
    return nil;
}

static dispatch_queue_t coverQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("spotifyglass.redesign.queue.covers", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static NSURLSession *coverSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.defaultSessionConfiguration;
        configuration.requestCachePolicy = NSURLRequestReturnCacheDataElseLoad;
        configuration.timeoutIntervalForRequest = 20;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    return session;
}

// The cover at `url`, decoded off the main thread; `done` on main, nil for none. Cancelled through the progress.
static NSProgress *loadCover(NSURL *url, void (^done)(UIImage *image)) {
    NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:1];
    void (^decode)(NSData *) = ^(NSData *data) {
        if (progress.cancelled) return;
        UIImage *image = data ? [[UIImage imageWithData:data] imageByPreparingForDisplay] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (progress.cancelled) return;
            progress.completedUnitCount = 1;
            done(image);
        });
    };
    if (url.isFileURL) {
        dispatch_async(coverQueue(), ^{ decode(progress.cancelled ? nil : [NSData dataWithContentsOfURL:url]); });
        return progress;
    }
    NSURLSessionDataTask *task = [coverSession() dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(coverQueue(), ^{ decode(error ? nil : data); });
    }];
    __weak NSURLSessionDataTask *weakTask = task;
    progress.cancellationHandler = ^{ [weakTask cancel]; };
    [task resume];
    return progress;
}

static BOOL appActive(void) {
    return UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
}

#pragma mark - the queue Spotify reports

@interface SGRQueueArtwork : NSObject
@property (nonatomic, strong) SPTPlayerTrack *occurrence;
@property (nonatomic, copy) NSIndexPath *path;
@property (nonatomic, copy) NSArray *sourceSize;
@end
@implementation SGRQueueArtwork
@end

@interface SGRQueueCoverRequest : NSObject
@property (nonatomic, strong) NSProgress *progress;
@property (nonatomic, strong) NSMapTable<UITableViewCell *, SGRQueueArtwork *> *cells;
@end
@implementation SGRQueueCoverRequest
@end
static char kCellArtwork;

// One section of the list: its heading, the line under it, its tracks, and whether a pick skips ahead to one.
@interface SGRQueueGroup : NSObject
@property (nonatomic, copy) NSString *title, *subtitle;
@property (nonatomic, copy) NSArray<SPTPlayerTrack *> *tracks;
@property (nonatomic) BOOL upcoming;
// The room the cover and title stand in and the toggles under them, as a section of no rows, so they ride with the list.
@property (nonatomic) BOOL controls;
// History, whose heading has Clear.
@property (nonatomic) BOOL history;
@end
@implementation SGRQueueGroup
@end

static SGRQueueGroup *groupOf(NSString *title, NSString *subtitle, NSArray<SPTPlayerTrack *> *tracks, BOOL upcoming) {
    SGRQueueGroup *group = [SGRQueueGroup new];
    group.title = title;
    group.subtitle = subtitle;
    group.tracks = tracks ?: @[];
    group.upcoming = upcoming;
    return group;
}

// Verified against Spotify 9.1.90's metadata (Retrine) and 9.2.6's (fetchQueue:on:, nextTracks, prevTracks).
@protocol SGRQueueSnapshot <NSObject>
@property (nonatomic, readonly) SPTPlayerTrack *track;
@property (nonatomic, readonly) NSArray *prevTracks;
@property (nonatomic, readonly) NSArray *nextTracks;
@end
@protocol SGRQueuePlayer <SPTPlayer>
- (void)fetchQueue:(void (^)(id<SGRQueueSnapshot>))callback on:(dispatch_queue_t)queue;
@end

// Moving a song in the queue, the way Spotify's own queue screen does it (Retrine, from Spotify 9.2.0's binary): a
// copy of the queue Spotify reported (copyWithZone:), its whole list of tracks to come in the new order
// (-[SPTPlayerQueueImplementation setNextTracks:]), and the copy handed back with a fresh SPTCommandOptions whose
// overrideRestrictions is on (-[SPTEsperantoPlayer setQueue:options:]). The copy keeps the reported queue's revision,
// so a move goes against the queue it was made on. Each track keeps its own uid and provider: the objects Spotify
// reported are moved, never new ones.
static BOOL queueEditable(id queue, id player) {
    static Class options;
    if (!options) options = NSClassFromString(@"SPTCommandOptions");
    return queue && options && [queue respondsToSelector:@selector(copyWithZone:)] && [queue respondsToSelector:NSSelectorFromString(@"setNextTracks:")]
        && [options instancesRespondToSelector:NSSelectorFromString(@"setOverrideRestrictions:")]
        && [player respondsToSelector:NSSelectorFromString(@"setQueue:options:")];
}

// Only a reorder sends a queue. Keep its revision; never use the submitted copy as an editable snapshot.
static void sendMove(id player, id queue, NSArray *next) {
    id copy = [queue copy];
    ((void (*)(id, SEL, NSArray *))objc_msgSend)(copy, NSSelectorFromString(@"setNextTracks:"), next);
    id options = [NSClassFromString(@"SPTCommandOptions") new];
    ((void (*)(id, SEL, BOOL))objc_msgSend)(options, NSSelectorFromString(@"setOverrideRestrictions:"), YES);
    ((id (*)(id, SEL, id, id))objc_msgSend)(player, NSSelectorFromString(@"setQueue:options:"), copy, options);
}

static NSArray *trackIdentity(SPTPlayerTrack *track) {
    if (![track isKindOfClass:NSClassFromString(@"SPTPlayerTrack")]) return nil;
    NSString *uri = SGURIString(track.URI), *uid = queueValue(track, @"UID");
    if (!uri.length || ![uid isKindOfClass:NSString.class] || !uid.length) return nil;
    return @[uri, uid, track.provider ?: @""];
}

static NSString *historyKey(SPTPlayerTrack *track) {
    NSString *uri = SGURIString(track.URI), *uid = queueValue(track, @"UID");
    if (!uri.length) return nil;
    return [NSString stringWithFormat:@"%@\t%@", uri, [uid isKindOfClass:NSString.class] ? uid : @""];
}

static NSArray<SPTPlayerTrack *> *queueTracks(NSArray *tracks, NSUInteger limit, BOOL history) {
    NSMutableArray *songs = [NSMutableArray new];
    if (![tracks isKindOfClass:NSArray.class]) return songs;
    for (SPTPlayerTrack *track in tracks) {
        if (![track isKindOfClass:NSClassFromString(@"SPTPlayerTrack")] || !track.trackTitle.length ||
            !SGURIString(track.URI) || (history && ![SGURIString(track.URI) hasPrefix:@"spotify:track:"])) continue;
        [songs addObject:track];
        if (songs.count == limit) break;
    }
    return songs;
}

// What a row shows, so a report that changed nothing in the list leaves it alone.
static NSArray<NSString *> *signatureOf(NSArray<SPTPlayerTrack *> *tracks) {
    NSMutableArray<NSString *> *signature = [NSMutableArray arrayWithCapacity:tracks.count];
    for (SPTPlayerTrack *track in tracks) {
        [signature addObject:[NSString stringWithFormat:@"%@\t%@\t%@\t%@", trackIdentity(track), SGURIString(track.URI), track.trackTitle, track.artistName ?: @""]];
    }
    return signature;
}

#pragma mark - a heading

// A heading of the Music app's queue: its title and the line under it, laid out by hand at the margin (the list is
// grouped, its headings not pinned by the table; placePins holds them).
@interface SGRQueueMusicHeader : UITableViewHeaderFooterView
@property (nonatomic, readonly) UILabel *title, *subtitle;
// History's Clear, at the heading's trailing end; hidden on the other headings.
@property (nonatomic, readonly) UIButton *action;
@property (nonatomic, copy) void (^onAction)(void);
- (void)setActionTitle:(NSString *)title;
- (CGFloat)heightForWidth:(CGFloat)width;
@end

@implementation SGRQueueMusicHeader

- (instancetype)initWithReuseIdentifier:(NSString *)identifier {
    if (!(self = [super initWithReuseIdentifier:identifier])) return nil;
    self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
    _title = [UILabel new];
    _title.textColor = SGRPrimary();
    _subtitle = [UILabel new];
    _subtitle.textColor = SGRSecondary();
    UIButtonConfiguration *clear = [UIButtonConfiguration plainButtonConfiguration];
    clear.baseForegroundColor = SGRPrimary();
    _action = [UIButton buttonWithConfiguration:clear primaryAction:nil];
    _action.hidden = YES;
    [_action addTarget:self action:@selector(acted) forControlEvents:UIControlEventTouchUpInside];
    for (UIView *view in @[_title, _subtitle, _action]) [self.contentView addSubview:view];
    [self takeFonts];
    return self;
}

- (void)acted {
    if (self.onAction) self.onAction();
}

- (void)setActionTitle:(NSString *)title {
    _action.hidden = !title.length;
    if (!title.length) return;
    UIButtonConfiguration *config = _action.configuration;
    config.title = title;
    _action.configuration = config;
    [self setNeedsLayout];
}

- (void)takeFonts {
    _title.font = cappedFont(UIFontTextStyleHeadline, UIFontWeightSemibold, UIContentSizeCategoryExtraExtraExtraLarge);
    _subtitle.font = cappedFont(UIFontTextStyleFootnote, UIFontWeightRegular, UIContentSizeCategoryExtraExtraExtraLarge);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self takeFonts];
}

- (CGFloat)heightForWidth:(CGFloat)width {
    BOOL line = _subtitle.text.length > 0;
    CGFloat height = (line ? kMusicHeadTopWithLine : kMusicHeadTop) + ceil(_title.font.lineHeight) + (line ? kMusicHeadBottomWithLine : kMusicHeadBottom);
    if (line) height += kMusicHeadGap + ceil(_subtitle.font.lineHeight);
    return height;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width, inner = MAX(0, width - 2 * kSideMargin);
    CGFloat y = _subtitle.text.length ? kMusicHeadTopWithLine : kMusicHeadTop;
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat actionWidth = 0;
    if (!_action.hidden) {
        CGSize size = [_action sizeThatFits:CGSizeMake(inner / 2, CGFLOAT_MAX)];
        actionWidth = ceil(size.width);
        CGFloat middle = y + ceil(_title.font.lineHeight) / 2;
        _action.frame = CGRectMake(rtl ? kSideMargin : width - kSideMargin - actionWidth, round(middle - size.height / 2), actionWidth, ceil(size.height));
        actionWidth += kMusicHeadActionGap;
    }
    _title.frame = CGRectMake(kSideMargin + (rtl ? actionWidth : 0), y, MAX(0, inner - actionWidth), ceil(_title.font.lineHeight));
    y = CGRectGetMaxY(_title.frame);
    _subtitle.hidden = !_subtitle.text.length;
    if (!_subtitle.hidden) _subtitle.frame = CGRectMake(kSideMargin, y + kMusicHeadGap, inner, ceil(_subtitle.font.lineHeight));
    _title.textAlignment = _subtitle.textAlignment = rtl ? NSTextAlignmentRight : NSTextAlignmentLeft;
}

@end

#ifndef __IPHONE_17_0
// UIKit calls it from iOS 13 on (back-deployed); an older SDK does not declare it.
@interface UIViewController (SGRIsAppearing)
- (void)viewIsAppearing:(BOOL)animated;
@end
#endif

@interface SGRQueueCutMask : CAGradientLayer
@end
@implementation SGRQueueCutMask
@end

// A table that says when it comes into a window or its `hidden` changes, so the queue stops while out of sight.
@interface SGRQueueAttachedTable : UITableView
@property (nonatomic, copy) void (^visibilityChanged)(void);
@end

@implementation SGRQueueAttachedTable
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.visibilityChanged) self.visibilityChanged();
}

- (void)setHidden:(BOOL)hidden {
    BOOL changed = self.hidden != hidden;
    [super setHidden:hidden];
    if (changed && self.visibilityChanged) self.visibilityChanged();
}
@end

static BOOL queueViewIsVisible(UIView *view) {
    if (!view.window || !appActive()) return NO;
    for (; view; view = view.superview) {
        if (view.hidden) return NO;
    }
    return YES;
}

// A queue report can replace the touched cell before UIKit begins reordering it. Decide who owns the pull at
// touch-down, while the original grip is still known; UIKit still receives the grip's touches. A pan over the list
// (the sheet's own dismissal included) waits for it, so a grip held moves the row rather than the sheet.
@interface SGRQueueGripTouch : UIGestureRecognizer
@end

@implementation SGRQueueGripTouch
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UIView *v = touches.anyObject.view; v && v != self.view; v = v.superview) {
        if ([NSStringFromClass(v.class) containsString:@"Reorder"]) {
            self.state = UIGestureRecognizerStateRecognized;
            return;
        }
    }
    self.state = UIGestureRecognizerStateFailed;
}

- (BOOL)shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    if (other == ((UITableView *)self.view).panGestureRecognizer) return YES;
    return [other isKindOfClass:UIPanGestureRecognizer.class] && other.view && [self.view.superview isDescendantOfView:other.view];
}

- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
@end

// The queue table: gripping a song's reorder control starts a drag at once rather than waiting through
// UIScrollView's 150 ms touch delay, while drags starting on the toggles or Clear still scroll the list.
@interface SGRQueueTableView : SGRQueueAttachedTable
@end

@implementation SGRQueueTableView
- (instancetype)initWithFrame:(CGRect)frame style:(UITableViewStyle)style {
    if (!(self = [super initWithFrame:frame style:style])) return nil;
    self.delaysContentTouches = NO;
    self.alwaysBounceVertical = YES;
    self.dragInteractionEnabled = NO;
    SGRQueueGripTouch *grip = [[SGRQueueGripTouch alloc] initWithTarget:nil action:nil];
    grip.cancelsTouchesInView = NO;
    grip.delaysTouchesEnded = NO;
    [self addGestureRecognizer:grip];
    return self;
}

- (BOOL)touchesShouldCancelInContentView:(UIView *)view {
    if ([view isKindOfClass:UIButton.class] || [view isKindOfClass:NSClassFromString(@"SGRQueueToggle")]) return YES;
    return [super touchesShouldCancelInContentView:view];
}
@end

#pragma mark - the list

@interface SGRPlayerQueueController : UITableViewController <SGPlayerStateObserver>
@property (nonatomic, copy) void (^visibilityChanged)(void);
// The room over the toggles where the sheet's cover and title stand, the toggles, and what is told how far the list
// has moved from where it rests (positive as it scrolls up), so the cover and the title ride with it.
@property (nonatomic) CGFloat headHeight;
// The toggles. The Music app pins them, and under them the heading of the songs passing beneath, to the top of its
// queue: they ride up with the list until they reach its top and stay there, the heading pushed out by the next one
// as its section ends, and the rows go out of sight under them. Both are drawn over the rows in the list's scroll view.
@property (nonatomic, strong) UIView *controls;
@property (nonatomic, copy) void (^scrolled)(CGFloat shift);
// Back to rest at once, unless a finger is on the list.
- (void)goToRest;
- (void)updateQueueVisibility;
@end

typedef NS_ENUM(NSUInteger, SGRQueueDragFinish) {
    SGRQueueDragEnd, SGRQueueDragCancel, SGRQueueDragReplaced, SGRQueueDragDisappear
};

static NSArray *reportKey(SPTPlayerState *state) {
    id revision = queueValue(state, @"queueRevision");
    if (!revision || ![SGPlayer() respondsToSelector:@selector(fetchQueue:on:)]) return nil;
    NSArray *queueKey = @[queueValue(state, @"playbackId") ?: NSNull.null, revision];
    return @[queueKey, trackIdentity(state.track) ?: SGURIString(state.track.URI) ?: @""];
}

@implementation SGRPlayerQueueController {
    NSArray<SPTPlayerTrack *> *_tracks;
    NSArray *_signature;
    NSArray<SPTPlayerTrack *> *_history;
    // The History Spotify reported last, oldest first, before the page's own carry and hiding (_history is drawn from it).
    NSArray *_past;
    SPTPlayerTrack *_current;
    NSArray *_reportedKey, *_completedKey;
    NSDictionary<NSIndexPath *, SGRQueueArtwork *> *_descriptors;
    BOOL _needsSync, _disappeared;
    BOOL _fetching;
    NSUInteger _fetchGeneration;
    UILabel *_empty;
    // Share pixels by source and size, never by the URI of the song that requested them.
    NSCache<NSArray *, UIImage *> *_covers;
    NSMutableDictionary<NSArray *, SGRQueueCoverRequest *> *_coming;
    NSArray<SGRQueueGroup *> *_groups;
    // The list opens on the songs to come, History above them: placed so once for the song playing, and again for the
    // next one while nobody is scrolling it.
    NSString *_placedFor;
    // An editable snapshot, held only until the next state fallback or edit.
    id _snapshot;
    id _reportPlayer, _dragPlayer;
    // A finger is moving a row: the list is not reloaded under it, and the queue Spotify reported meanwhile is shown once
    // it lets go.
    BOOL _reordering;
    BOOL _movedRow, _finishingDrop, _optimisticMove;
    // The submitted move's playback ID and queue revision.
    NSArray *_submittedKey;
    // Until when (CACurrentMediaTime) a read of that revision may still predate the move (kSubmittedWait).
    CFTimeInterval _submittedUntil;
    id _dragSnapshot;
    NSIndexPath *_dragSource, *_dragDestination;
    NSUInteger _dragGeneration;
    // The snapping between rest and History: where a drag started, and its tick.
    CGFloat _dragStart;
    UIImpactFeedbackGenerator *_feedback;
    BOOL _hapticArmed;
    // The heading held under the toggles at the top and the section it was last set for (NSNotFound once the list
    // changed, so it is set again), the section held now (NSNotFound for none), and the line in the list's visible
    // frame above which its rows are out of sight (0 while nothing is held).
    SGRQueueMusicHeader *_pinnedHeading;
    NSInteger _pinnedSection, _heldSection;
    CGFloat _cut;
    // A new song playing: the song after it, by historyKey, and where it stood on screen a moment ago. The list is put at
    // rest at once, so the cover and the title, which follow its offset, stay where they are, and its rows slide up from
    // where they stood (slideRowsBy:).
    NSString *_anchorKey;
    CGFloat _anchorY, _slideDelta;
    // The new song's own row as it stood a moment ago, which rises into the room at the top (risePicked).
    UIView *_pickedSnap;
    CGRect _pickedFrame;
    NSMutableOrderedSet<NSString *> *_hiddenHistory;
    CFTimeInterval _slideStart;
    // How far the rows still stood below their places when a report reloaded them mid-slide.
    CGFloat _slideRemaining;
    // The songs to come before the one picked, as they stood a moment ago: they move up with the rows after them and
    // fade, rather than vanish and leave a gap (carryOffSkippedBy:).
    NSArray<UIView *> *_skippedSnaps;
    NSArray<NSValue *> *_skippedFrames;
    // A song picked on this page. Spotify keeps no record the page can show for it: History as the page showed it, with
    // the song that was playing, is carried on (_carry) ahead of what Spotify records once the song picked is playing.
    // _carryTarget is the song picked; _carryPhase 0 until it plays, 1 while it plays (_carryBase follows the newest song
    // Spotify records meanwhile), 2 once it has moved on. Let go once Spotify has recorded a whole History's worth since.
    NSArray<SPTPlayerTrack *> *_carry;
    SPTPlayerTrack *_carryTarget, *_carryFrom, *_carryBase;
    NSInteger _carryPhase;
    // A song of History picked: the list glides back down to rest; what Spotify reports meanwhile is held (_heldShow,
    // showTracks:'s three arguments) and shown once it is at rest.
    BOOL _returning;
    NSArray *_heldShow;
    NSUInteger _returnGeneration;
    // The row a finger is moving, drawn lifted (lift:).
    __weak UITableViewCell *_lifted;
}

- (void)dealloc {
    [self stopCoversExcept:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (instancetype)init {
    if (!(self = [super initWithStyle:UITableViewStyleGrouped])) return nil;
    self.title = @"Playing Next";
    _hiddenHistory = [NSMutableOrderedSet orderedSet];
    _groups = @[];
    _pinnedSection = _heldSection = NSNotFound;
    return self;
}

- (void)loadView {
    SGRQueueTableView *table = [[SGRQueueTableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    table.delegate = self;
    table.dataSource = self;
    __weak typeof(self) weakSelf = self;
    table.visibilityChanged = ^{ [weakSelf tableVisibilityChanged]; };
    self.tableView = table;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    UITableView *table = self.tableView;
    table.backgroundColor = UIColor.clearColor;
    table.separatorStyle = UITableViewCellSeparatorStyleNone;
    table.sectionHeaderTopPadding = 0;
    table.sectionFooterHeight = CGFLOAT_MIN;
    table.estimatedSectionFooterHeight = 0;
    table.estimatedSectionHeaderHeight = 0;
    table.estimatedRowHeight = 0;
    table.cellLayoutMarginsFollowReadableWidth = NO;
    table.tableHeaderView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 0, CGFLOAT_MIN)];
    table.rowHeight = kMusicCoverSide + 2 * kMusicRowPad;
    [table registerClass:SGRQueueMusicHeader.class forHeaderFooterViewReuseIdentifier:@"heading"];
    [table registerClass:UITableViewHeaderFooterView.class forHeaderFooterViewReuseIdentifier:@"controls"];
    // The grips on the songs to come: the table stays in editing mode, rows still picked with a tap.
    table.allowsSelectionDuringEditing = YES;
    table.editing = YES;
    table.accessibilityIdentifier = @"sigma.player.queue";
    _empty = [UILabel new];
    _empty.text = @"No songs are in the queue.";
    _empty.font = cappedFont(UIFontTextStyleBody, UIFontWeightRegular, UIContentSizeCategoryAccessibilityMedium);
    _empty.textColor = [UIColor colorWithWhite:1 alpha:kMusicEmptyAlpha];
    _empty.textAlignment = NSTextAlignmentCenter;
    _empty.numberOfLines = 0;
    _covers = [NSCache new];
    _coming = [NSMutableDictionary dictionary];
    SPTPlayerState *state = SGPlayerState();
    _reportPlayer = SGPlayer();
    _reportedKey = reportKey(state);
    _needsSync = YES;
    [self showPlayerState:state key:_reportedKey];
    SGAddPlayerStateObserver(self);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(suspendQueue) name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(syncVisibleQueue) name:UIApplicationDidBecomeActiveNotification object:nil];
}

- (BOOL)queueIsVisible {
    return !_disappeared && queueViewIsVisible(self.viewIfLoaded);
}

- (void)suspendQueue {
    _needsSync = YES;
    _fetchGeneration++;
    _fetching = NO;
    _snapshot = nil;
    // A move still within its wait stays submitted, so a quick hide and show cannot take the old queue for Spotify's or
    // send the move twice; the read on the way back waits out the rest (refreshQueue). One past its wait is let go.
    if (_submittedKey && CACurrentMediaTime() >= _submittedUntil) [self releaseSubmission];
    _completedKey = nil;
    _returnGeneration++;
    _returning = NO;
    _heldShow = nil;
    [self stopCoversExcept:nil];
}

- (void)syncVisibleQueue {
    if (![self queueIsVisible]) return;
    if (_reportedKey && !_fetching && ![_reportedKey isEqual:_completedKey]) _needsSync = YES;
    if (_needsSync) [self takeState:SGPlayerState()];
    [self repaintVisibleArtwork];
}

- (void)updateQueueVisibility {
    if ([self queueIsVisible]) [self syncVisibleQueue];
    else if (_reordering) [self finishReordering:SGRQueueDragDisappear];
    else [self suspendQueue];
}

- (void)tableVisibilityChanged {
    if (self.viewIfLoaded.window) _disappeared = NO;
    [self updateQueueVisibility];
    if (self.visibilityChanged) self.visibilityChanged();
}

- (void)resumeQueueOnAppearance {
    _disappeared = NO;
    [self syncVisibleQueue];
}

- (void)viewIsAppearing:(BOOL)animated {
    [super viewIsAppearing:animated];
    [self resumeQueueOnAppearance];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (_disappeared) [self resumeQueueOnAppearance];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (_reordering) _disappeared = YES;
    [self finishReordering:SGRQueueDragDisappear];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    _disappeared = YES;
    [self suspendQueue];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    _empty.font = cappedFont(UIFontTextStyleBody, UIFontWeightRegular, UIContentSizeCategoryAccessibilityMedium);
}

#pragma mark - the player

// Two reports of one song: by its queue identity, or by its URI where Spotify gave it a new uid (autoplay's songs take
// one as they start).
static BOOL sameSong(SPTPlayerTrack *a, SPTPlayerTrack *b) {
    if (!a || !b) return NO;
    NSString *keyA = historyKey(a), *keyB = historyKey(b);
    if (keyA && [keyA isEqualToString:keyB ?: @""]) return YES;
    NSString *uriA = SGURIString(a.URI);
    return uriA.length && [uriA isEqualToString:SGURIString(b.URI) ?: @""];
}

// The state's History, oldest first (Spotify lists it newest first).
static NSArray *statePast(SPTPlayerState *state) {
    return [state.reverse isKindOfClass:NSArray.class] ? state.reverse.reverseObjectEnumerator.allObjects : @[];
}

// Where `track` last stands in `tracks`: by identity, or by URI when no identity matches.
static NSUInteger lastIndexOf(NSArray<SPTPlayerTrack *> *tracks, SPTPlayerTrack *track) {
    if (!track) return NSNotFound;
    NSString *key = historyKey(track), *uri = SGURIString(track.URI);
    NSUInteger byURI = NSNotFound;
    for (NSUInteger i = tracks.count; i-- > 0;) {
        if (key && [historyKey(tracks[i]) isEqualToString:key]) return i;
        if (byURI == NSNotFound && uri.length && [SGURIString(tracks[i].URI) isEqualToString:uri]) byURI = i;
    }
    return byURI;
}

- (void)showPlayerState:(SPTPlayerState *)state key:(NSArray *)key {
    BOOL keepHistory = key && [historyKey(_current) isEqualToString:historyKey(state.track)];
    if (!keepHistory) _optimisticMove = NO;
    NSArray *past = keepHistory ? _past : statePast(state);
    [self showTracks:_optimisticMove ? _tracks : state.future past:past current:state.track];
}

// The songs Spotify recorded after the carry's base: everything it has when there was none, nothing when the base has
// left it (Spotify went back past it, from the lock screen or another device: the carry is let go).
- (NSArray<SPTPlayerTrack *> *)carriedOn:(NSArray<SPTPlayerTrack *> *)history {
    if (!_carryBase) return history;
    NSUInteger at = lastIndexOf(history, _carryBase);
    return at == NSNotFound ? @[] : [history subarrayWithRange:NSMakeRange(at + 1, history.count - at - 1)];
}

// History as the page keeps it, followed on every report (shown or not): a song playing is no longer hidden as
// skipped, and the carry follows the song picked (see _carry).
- (void)noteHistory:(NSArray *)past current:(SPTPlayerTrack *)current {
    if (!current) return;
    NSString *key = historyKey(current);
    if (key) [_hiddenHistory removeObject:key];
    if (!_carry) return;
    NSArray<SPTPlayerTrack *> *history = queueTracks(past, NSUIntegerMax, YES);
    if (_carryPhase < 2 && sameSong(current, _carryTarget)) {
        _carryPhase = 1;
        _carryBase = history.lastObject;
        return;
    }
    if (_carryPhase == 0) {
        // Not yet the song picked. Anything but the song that was playing means the pick did not take.
        if (!sameSong(current, _carryFrom)) [self dropCarry];
        return;
    }
    _carryPhase = 2;
    BOOL rewound = _carryBase && lastIndexOf(history, _carryBase) == NSNotFound;
    if (rewound || [self carriedOn:history].count >= kHistoryRows) [self dropCarry];
}

- (void)dropCarry {
    _carry = nil;
    _carryTarget = _carryFrom = _carryBase = nil;
    _carryPhase = 0;
}

// A song picked on this page: History as shown, less `replayed`, with the song playing after it.
- (void)carryHistoryTo:(SPTPlayerTrack *)target replaying:(SPTPlayerTrack *)replayed {
    if (!target) return;
    NSMutableArray<SPTPlayerTrack *> *carry = [(_history ?: @[]) mutableCopy];
    if (replayed) {
        NSUInteger at = [carry indexOfObjectIdenticalTo:replayed];
        if (at == NSNotFound) at = lastIndexOf(carry, replayed);
        if (at != NSNotFound) [carry removeObjectAtIndex:at];
    }
    [carry addObjectsFromArray:queueTracks(_current ? @[_current] : @[], 1, YES)];
    _carry = carry;
    _carryTarget = target;
    _carryFrom = _current;
    _carryBase = nil;
    _carryPhase = 0;
}

- (void)takeState:(SPTPlayerState *)state {
    if (state != SGPlayerState()) return;
    id source = SGPlayer();
    if (_reportPlayer != source) {
        _reportPlayer = source;
        ++_fetchGeneration;
        _fetching = _optimisticMove = NO;
        _reportedKey = _completedKey = nil;
        _snapshot = nil;
        [self releaseSubmission];
    }
    [self noteHistory:statePast(state) current:state.track];
    if (![self queueIsVisible]) {
        [self suspendQueue];
        return;
    }
    NSArray *key = reportKey(state);
    BOOL sameReport = [_reportedKey isEqual:key];
    BOOL needsSync = _needsSync;
    _needsSync = NO;
    if (sameReport) {
        if (needsSync) {
            [self showPlayerState:state key:key];
            if (!_fetching && ![_completedKey isEqual:key]) [self refreshQueue];
        }
        return;
    }
    _reportedKey = key;
    _snapshot = nil;
    _completedKey = nil;
    [self showPlayerState:state key:key];
    if (key && !_fetching) [self refreshQueue];
}

// Before the list changes: whether it rests, and when `current` is a song that was to come (a pick, a skip, the song
// ending), where the song after it stands on screen. Read from the list as it still is.
- (void)noteStandingAtRest:(BOOL *)atRest anchorKey:(NSString **)anchorKey anchorY:(CGFloat *)anchorY current:(SPTPlayerTrack *)current {
    UITableView *table = self.tableView;
    *atRest = fabs(table.contentOffset.y - [self restOffset]) < 1.5;
    NSString *currentKey = historyKey(current);
    if (!currentKey || [currentKey isEqualToString:historyKey(_current) ?: @""]) return;
    NSUInteger at = NSNotFound, byURI = NSNotFound;
    NSString *uri = SGURIString(current.URI);
    for (NSUInteger i = 0; i < _tracks.count; i++) {
        if ([historyKey(_tracks[i]) isEqualToString:currentKey]) {
            at = i;
            break;
        }
        if (byURI == NSNotFound && uri && [SGURIString(_tracks[i].URI) isEqualToString:uri]) byURI = i;
    }
    // The song that began playing is its row by URI when the queue's uid for it is not the one the row carries.
    if (at == NSNotFound) at = byURI;
    _pickedSnap = nil;
    _skippedSnaps = nil;
    _skippedFrames = nil;
    // The songs before it, skipped: pictures of the rows still on screen, carried off with the rows.
    if (at != NSNotFound && at > 0) {
        NSMutableArray<UIView *> *snaps = [NSMutableArray array];
        NSMutableArray<NSValue *> *frames = [NSMutableArray array];
        for (NSUInteger i = 0; i < at; i++) {
            NSString *skippedKey = historyKey(_tracks[i]);
            NSIndexPath *path = skippedKey ? [self pathOfKey:skippedKey] : nil;
            if (!path || path.section >= table.numberOfSections || path.row >= [table numberOfRowsInSection:path.section]) continue;
            UITableViewCell *cell = [table cellForRowAtIndexPath:path];
            if (!cell || cell.hidden || cell.alpha <= 0.01) continue;
            CGRect frame = cell.frame;
            frame.origin.y -= table.contentOffset.y;
            if (CGRectGetMaxY(frame) <= _cut || CGRectGetMinY(frame) >= table.bounds.size.height) continue;
            UIView *snap = [cell snapshotViewAfterScreenUpdates:NO];
            if (!snap) continue;
            [snaps addObject:snap];
            [frames addObject:[NSValue valueWithCGRect:frame]];
        }
        if (snaps.count) {
            _skippedSnaps = snaps;
            _skippedFrames = frames;
        }
    }
    NSString *pickedKey = at == NSNotFound ? nil : historyKey(_tracks[at]);
    NSIndexPath *picked = pickedKey ? [self pathOfKey:pickedKey] : nil;
    UITableViewCell *pickedCell = picked && picked.section < table.numberOfSections && picked.row < [table numberOfRowsInSection:picked.section]
        ? [table cellForRowAtIndexPath:picked] : nil;
    if (pickedCell && !pickedCell.hidden && pickedCell.alpha > 0.01) {
        CGRect frame = pickedCell.frame;
        frame.origin.y -= table.contentOffset.y;
        if (CGRectGetMaxY(frame) > 0 && CGRectGetMinY(frame) < table.bounds.size.height) {
            _pickedSnap = [pickedCell snapshotViewAfterScreenUpdates:NO];
            _pickedFrame = frame;
        }
    }
    if (at == NSNotFound || at + 1 >= _tracks.count) return;
    NSString *key = historyKey(_tracks[at + 1]);
    NSIndexPath *path = key ? [self pathOfKey:key] : nil;
    if (!path || path.section >= table.numberOfSections || path.row >= [table numberOfRowsInSection:path.section]) return;
    CGRect row = [table rectForRowAtIndexPath:path];
    CGFloat y = CGRectGetMinY(row) - table.contentOffset.y;
    if (y > -row.size.height && y < table.bounds.size.height) {
        *anchorKey = key;
        *anchorY = y;
    }
}

// The row of a song to come, by historyKey.
- (NSIndexPath *)pathOfKey:(NSString *)key {
    for (NSUInteger s = 0; s < _groups.count; s++) {
        if (!_groups[s].upcoming) continue;
        NSArray<SPTPlayerTrack *> *tracks = _groups[s].tracks;
        for (NSUInteger r = 0; r < tracks.count; r++) {
            if ([historyKey(tracks[r]) isEqualToString:key]) return [NSIndexPath indexPathForRow:(NSInteger)r inSection:(NSInteger)s];
        }
    }
    return nil;
}

- (void)showTracks:(NSArray *)next past:(NSArray *)past current:(SPTPlayerTrack *)current {
    if (_reordering || _returning) {
        _heldShow = @[next ?: NSNull.null, past ?: NSNull.null, current ?: NSNull.null];
        return;
    }
    BOOL atRest = NO, preserveOffset = NO;
    CGFloat oldRest = 0, oldOffset = 0, anchorY = 0;
    NSString *anchorKey = nil;
    if (self.isViewLoaded && self.tableView.window) {
        [self noteStandingAtRest:&atRest anchorKey:&anchorKey anchorY:&anchorY current:current];
        preserveOffset = !atRest && [_placedFor isEqualToString:[self placementKey:current]];
        if (preserveOffset) {
            oldRest = [self restOffset];
            oldOffset = self.tableView.contentOffset.y;
        }
    }
    _tracks = queueTracks(next, kMaxRows, NO);
    _past = past;
    NSArray *history = queueTracks(past, NSUIntegerMax, YES);
    // Carried on from a pick (see _carry): what the page showed, then what Spotify has recorded since the song picked
    // played (nothing before), each song once, at its latest place, never the song playing.
    BOOL carried = _carry != nil;
    if (carried) history = _carryPhase < 2 ? @[] : [self carriedOn:history];
    _history = history.count > kHistoryRows ? [history subarrayWithRange:NSMakeRange(history.count - kHistoryRows, kHistoryRows)] : history;
    if (_hiddenHistory.count) {
        _history = [_history filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SPTPlayerTrack *track, NSDictionary *bindings) {
            return ![self->_hiddenHistory containsObject:historyKey(track)];
        }]];
    }
    if (carried) {
        NSMutableArray<SPTPlayerTrack *> *kept = [NSMutableArray array];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        NSArray<SPTPlayerTrack *> *all = [_carry arrayByAddingObjectsFromArray:_history];
        for (SPTPlayerTrack *track in all.reverseObjectEnumerator) {
            NSString *key = historyKey(track);
            if ((key && [seen containsObject:key]) || sameSong(track, current)) continue;
            if (key) [seen addObject:key];
            [kept insertObject:track atIndex:0];
            if (kept.count == kHistoryRows) break;
        }
        _history = kept;
    }
    _current = current;
    NSArray *signature = [self signature];
    // Rebuilt every time, so the rows hold the very objects Spotify reported last (a move hands them back).
    _groups = [self musicGroups];
    [self reconcileArtworkRepainting:[_signature isEqual:signature]];
    if ([_signature isEqual:signature]) return;
    _signature = signature;
    [self placeEmpty];
    _pinnedSection = NSNotFound;
    // The list was at rest and its content changed: History's length does, so the rest moves, and the list goes to the
    // new one.
    if (atRest) _placedFor = nil;
    if (anchorKey) {
        _anchorKey = anchorKey;
        _anchorY = anchorY;
    }
    _slideRemaining = [self slideOnScreen];
    [self.tableView reloadData];
    [self placeAtUpcomingForcingLayout:YES];
    // Taken by a slide placing started, or left unused where placing stopped early: never left for a later placing.
    _slideRemaining = 0;
    if (preserveOffset) [self restoreOffsetY:oldOffset + [self restOffset] - oldRest];
}

- (NSArray *)signature {
    return @[signatureOf(_history), signatureOf(_current ? @[_current] : @[]), signatureOf(_tracks), [self sourcesOf:_tracks],
             @(_optimisticMove || queueEditable(_snapshot, _reportPlayer))];
}

- (NSArray<NSNumber *> *)sourcesOf:(NSArray<SPTPlayerTrack *> *)tracks {
    NSMutableArray<NSNumber *> *sources = [NSMutableArray arrayWithCapacity:tracks.count];
    for (SPTPlayerTrack *track in tracks) [sources addObject:@(sourceOf(track))];
    return sources;
}

// The line under Continue Playing, where the Music app names what playing started from: an album's title, read off its
// songs while the context playing is that album. Nil for any other context, a playlist included.
static NSString *playingFrom(NSArray<SPTPlayerTrack *> *run) {
    NSString *context = SGURIString(SGPlayerState().contextURI);
    if (![context hasPrefix:@"spotify:album:"]) return nil;
    for (SPTPlayerTrack *track in run) {
        id album = [track.metadata isKindOfClass:NSDictionary.class] ? track.metadata[@"album_title"] : nil;
        id albumURI = [track.metadata isKindOfClass:NSDictionary.class] ? track.metadata[@"album_uri"] : nil;
        if ([albumURI isKindOfClass:NSString.class] && ![albumURI isEqualToString:context]) continue;
        if ([album isKindOfClass:NSString.class] && [album length]) return [NSString stringWithFormat:@"From %@", album];
    }
    return nil;
}

// History, then the songs to come in runs by where they come from, each under its heading. The song playing has none,
// being the sheet's own title over the list.
- (NSArray<SGRQueueGroup *> *)musicGroups {
    NSMutableArray<SGRQueueGroup *> *groups = [NSMutableArray array];
    if (_history.count) {
        SGRQueueGroup *history = groupOf(@"History", nil, _history, NO);
        history.history = YES;
        [groups addObject:history];
    }
    SGRQueueGroup *controls = groupOf(nil, nil, @[], NO);
    controls.controls = YES;
    [groups addObject:controls];
    BOOL context = NO;
    NSMutableArray<SPTPlayerTrack *> *run = nil;
    SGRQueueSource runSource = SGRQueueSourceContext;
    for (SPTPlayerTrack *track in [_tracks arrayByAddingObject:(id)NSNull.null]) {
        BOOL end = track == (id)NSNull.null;
        SGRQueueSource source = end ? runSource : sourceOf(track);
        if (run.count && (end || source != runSource)) {
            NSString *title, *subtitle = nil;
            if (runSource == SGRQueueSourceQueued) {
                title = @"Playing Next";
            } else if (runSource == SGRQueueSourceAutoplay) {
                title = context ? @"Autoplay" : @"Continue Playing";
                subtitle = @"Autoplaying similar music";
            } else {
                title = @"Continue Playing";
                subtitle = playingFrom(run);
                context = YES;
            }
            [groups addObject:groupOf(title, subtitle, run, YES)];
            run = nil;
        }
        if (end) break;
        if (!run) run = [NSMutableArray array];
        runSource = source;
        [run addObject:track];
    }
    return groups;
}

- (NSUInteger)controlsSection {
    for (NSUInteger i = 0; i < _groups.count; i++) if (_groups[i].controls) return i;
    return NSNotFound;
}

// Where the list rests: the cover and title over the toggles at its top, History above, out of sight.
- (CGFloat)restOffset {
    UITableView *table = self.tableView;
    NSUInteger controls = [self controlsSection];
    if (controls == NSNotFound) return -table.adjustedContentInset.top;
    return CGRectGetMinY([table rectForSection:(NSInteger)controls]) - table.adjustedContentInset.top;
}

- (NSString *)placementKey:(SPTPlayerTrack *)track {
    return [NSString stringWithFormat:@"%@\t%.1f", SGURIString(track.URI) ?: @"", self.headHeight];
}

// The list opens at rest, and goes back to it for each new song while nobody is scrolling it. The rows under the
// toggles always reach the bottom of the list, so the rest can be scrolled to however few songs are left.
- (void)placeAtUpcomingForcingLayout:(BOOL)forceLayout {
    if (!self.isViewLoaded || _reordering) return;
    UITableView *table = self.tableView;
    if (table.bounds.size.height < 1) return;
    // Gliding back to rest already (returnToRest): a layout pass meanwhile does not jump it there.
    if (_returning) {
        [self reportScroll];
        return;
    }
    if (forceLayout) [table layoutIfNeeded];
    NSUInteger controls = [self controlsSection];
    CGFloat below = controls == NSNotFound ? 0 : table.contentSize.height - CGRectGetMinY([table rectForSection:(NSInteger)controls]);
    CGFloat room = MAX(0, table.bounds.size.height - table.adjustedContentInset.top - below);
    if (fabs(table.contentInset.bottom - room) > 0.5) {
        UIEdgeInsets inset = table.contentInset;
        inset.bottom = room;
        table.contentInset = inset;
    }
    NSString *track = [self placementKey:_current];
    if ([_placedFor isEqualToString:track] || table.tracking || table.dragging || table.decelerating) {
        _anchorKey = nil;
        _pickedSnap = nil;
        _skippedSnaps = nil;
        _skippedFrames = nil;
        [self reportScroll];
        return;
    }
    _placedFor = track;
    CGFloat rest = [self restOffset];
    // A new song is playing: how far the song after it stood below where it stands at rest. The list itself goes to rest
    // at once, so nothing that follows its offset moves; the rows slide instead.
    CGFloat slide = 0;
    if (_anchorKey) {
        NSIndexPath *path = [self pathOfKey:_anchorKey];
        if (path) slide = _anchorY - (CGRectGetMinY([table rectForRowAtIndexPath:path]) - rest);
        _anchorKey = nil;
    }
    table.contentOffset = CGPointMake(0, rest);
    [self reportScroll];
    [self slideRowsBy:slide forcingLayout:forceLayout];
    [self carryOffSkippedBy:slide];
    [self risePicked];
}

// The songs skipped by a pick: their rows' pictures move up with the rows after them and fade, cut off where the songs
// to come begin. Not under Reduce Motion.
- (void)carryOffSkippedBy:(CGFloat)slide {
    NSArray<UIView *> *snaps = _skippedSnaps;
    NSArray<NSValue *> *frames = _skippedFrames;
    _skippedSnaps = nil;
    _skippedFrames = nil;
    UITableView *table = self.tableView;
    if (!snaps.count || snaps.count != frames.count || !table.window || SGRReduceMotion()) return;
    CGFloat offset = table.contentOffset.y, top = CGFLOAT_MAX;
    for (NSValue *frame in frames) top = MIN(top, CGRectGetMinY(frame.CGRectValue));
    top = MAX(top, _cut);
    UIView *clip = [[UIView alloc] initWithFrame:CGRectMake(0, offset + top, table.bounds.size.width, MAX(0, table.bounds.size.height - top))];
    clip.clipsToBounds = YES;
    clip.userInteractionEnabled = NO;
    clip.layer.zPosition = 50;
    [table addSubview:clip];
    for (NSUInteger i = 0; i < snaps.count; i++) {
        UIView *snap = snaps[i];
        snap.userInteractionEnabled = NO;
        snap.frame = CGRectOffset(frames[i].CGRectValue, 0, -top);
        [clip addSubview:snap];
    }
    CGFloat rise = slide > 0.5 && slide <= table.bounds.size.height ? slide : 0;
    SGRAnimate(SGRMotionLayout, ^{
        for (UIView *snap in snaps) {
            snap.transform = CGAffineTransformMakeTranslation(0, -rise);
            snap.alpha = 0;
        }
    }, ^(BOOL finished) {
        [clip removeFromSuperview];
    });
}

// The new song's row, gone from the list once it plays, carried up into the room at the top where the cover and title
// stand, fading as it goes, while the rows after it slide up into its place. Not under Reduce Motion.
- (void)risePicked {
    UIView *snap = _pickedSnap;
    CGRect frame = _pickedFrame;
    _pickedSnap = nil;
    UITableView *table = self.tableView;
    if (!snap || !table.window || SGRReduceMotion()) return;
    CGFloat offset = table.contentOffset.y;
    snap.userInteractionEnabled = NO;
    snap.frame = CGRectOffset(frame, 0, offset);
    snap.layer.zPosition = 50;
    [table addSubview:snap];
    CGFloat top = offset + MAX(0, (self.headHeight - frame.size.height) / 2);
    SGRAnimate(SGRMotionLayout, ^{
        snap.frame = (CGRect){CGPointMake(frame.origin.x, top), frame.size};
        snap.alpha = 0;
    }, ^(BOOL finished) {
        [snap removeFromSuperview];
    });
}

// The slide's length, SGRMotionLayout's.
static const CFTimeInterval kSlideDuration = 0.45;

// The rows and headings shown, drawn `delta` lower than they are and moved up to where they are: a new song's
// following ones rising to the top of the list. Only transforms, so the list's offset stays at rest. A report that
// comes while the slide is on its way takes the rest of the distance from where the rows it replaces stood. Not under
// Reduce Motion.
- (void)slideRowsBy:(CGFloat)delta forcingLayout:(BOOL)forceLayout {
    UITableView *table = self.tableView;
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat remaining = _slideRemaining;
    _slideRemaining = 0;
    if (delta < 0.5 && remaining > 0.5) delta = remaining;
    _slideDelta = 0;
    if (delta < 0.5 || delta > table.bounds.size.height || !table.window || SGRReduceMotion()) return;
    _slideDelta = delta;
    _slideStart = now;
    if (forceLayout) [table layoutIfNeeded];
    NSMutableArray<UIView *> *moving = [NSMutableArray arrayWithArray:table.visibleCells];
    // A heading standing at the top under the toggles stays where it is; headings further down move with their rows.
    NSUInteger controls = [self controlsSection];
    CGFloat fixedBottom = self.headHeight + kMusicControlsHeight + kMusicControlsBelow + 0.5;
    for (NSInteger s = 0; s < table.numberOfSections; s++) {
        UIView *head = [table headerViewForSection:s];
        if (!head || (NSUInteger)s == controls) continue;
        if (CGRectGetMinY([table rectForHeaderInSection:s]) - table.contentOffset.y <= fixedBottom) continue;
        [moving addObject:head];
    }
    CGAffineTransform from = CGAffineTransformMakeTranslation(0, delta);
    for (UIView *view in moving) view.transform = from;
    SGRAnimate(SGRMotionLayout, ^{
        for (UIView *view in moving) view.transform = CGAffineTransformIdentity;
    }, nil);
}

// How far below their places the rows of a slide on its way stand on screen now (their presentation), 0 with none.
- (CGFloat)slideOnScreen {
    if (_slideDelta <= 0 || CACurrentMediaTime() - _slideStart > kSlideDuration) return 0;
    CGFloat most = 0;
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        CALayer *shown = cell.layer.presentationLayer;
        if (shown) most = MAX(most, (CGFloat)shown.transform.m42);
    }
    return most;
}

- (void)goToRest {
    _placedFor = nil;
    [self placeAtUpcomingForcingLayout:YES];
}

- (void)reportScroll {
    if (!self.isViewLoaded) return;
    [self placePins];
    // To the pixel: the cover and the title ride on it with the rows, which the list moves by the pixel.
    CGFloat pixels = self.tableView.traitCollection.displayScale ?: UIScreen.mainScreen.scale;
    if (self.scrolled) self.scrolled(round((self.tableView.contentOffset.y - [self restOffset]) * pixels) / pixels);
}

// The rows' fade into what is held at the top: they are gone this far over its bottom edge.
static const CGFloat kPinFade = 8;

static void clearCut(UIView *view) {
    if ([view.layer.mask isKindOfClass:SGRQueueCutMask.class]) view.layer.mask = nil;
}

// Hides the part of `view` (a row or a heading of the list) over `cut`, in the list's visible frame, fading over
// kPinFade; the whole view again for a cut of 0.
static void cutUnder(UIView *view, UITableView *table, CGFloat cut) {
    CGFloat top = CGRectGetMinY([table convertRect:view.bounds fromView:view]) - table.contentOffset.y;
    CGFloat hidden = cut - top;
    if (cut <= 0 || hidden <= -kPinFade) {
        clearCut(view);
        return;
    }
    CGFloat height = MAX(1, view.bounds.size.height);
    if (view.layer.mask && ![view.layer.mask isKindOfClass:SGRQueueCutMask.class]) return;
    CAGradientLayer *mask = (CAGradientLayer *)view.layer.mask;
    if (!mask) {
        mask = [SGRQueueCutMask layer];
        mask.colors = @[(id)UIColor.clearColor.CGColor, (id)UIColor.blackColor.CGColor];
        view.layer.mask = mask;
    }
    mask.frame = view.bounds;
    mask.locations = @[@(MAX(0, MIN(1, (hidden - kPinFade) / height))), @(MAX(0, MIN(1, hidden / height)))];
}

// What is held at the top stands over the rows whatever order the list adds them in.
static const CGFloat kPinZ = 100;

// The toggles and the heading held at the top (see `controls`): placed after every move of the list, the rows under
// them hidden as they pass.
- (void)placePins {
    UITableView *table = self.tableView;
    UIView *controls = self.controls;
    NSUInteger section = [self controlsSection];
    if (!controls || section == NSNotFound || (NSInteger)section >= table.numberOfSections) {
        controls.hidden = YES;
        _pinnedHeading.hidden = YES;
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGFloat offset = table.contentOffset.y, width = table.bounds.size.width;
    // Where the toggles stand in the list, under the room the cover and title stand in; once the list has carried them
    // to its top, held there.
    CGFloat natural = CGRectGetMinY([table rectForSection:(NSInteger)section]) + self.headHeight - offset;
    BOOL pinned = natural < 0;
    if (controls.superview != table) {
        [table addSubview:controls];
        controls.layer.zPosition = kPinZ;
    }
    controls.hidden = NO;
    controls.frame = CGRectMake(kSideMargin, offset + MAX(0, natural), MAX(0, width - 2 * kSideMargin), kMusicControlsHeight);
    CGFloat cut = 0, bottom = kMusicControlsHeight + kMusicControlsBelow;
    NSInteger held = NSNotFound;
    CGFloat heldY = 0, heldHeight = 0;
    if (pinned) {
        cut = bottom;
        // The heading held is the last one to have reached the toggles while its section still reaches under them; the
        // next one coming up pushes it out as its section ends.
        for (NSInteger s = (NSInteger)section + 1; s < table.numberOfSections; s++) {
            if (![self groupAt:s].tracks.count) continue;
            CGRect head = [table rectForHeaderInSection:s];
            if (CGRectGetMinY(head) - offset > bottom + 0.5) break;
            CGFloat end = CGRectGetMaxY([table rectForSection:s]) - offset;
            if (end <= bottom + 0.5) continue;
            held = s;
            heldHeight = head.size.height;
            heldY = MIN(bottom, end - heldHeight);
        }
        if (held != NSNotFound) cut = MAX(bottom, heldY + heldHeight);
    } else {
        // History pulled down: its heading (History and Clear) is held at the list's top while its songs pass under it.
        for (NSInteger s = 0; s < (NSInteger)section; s++) {
            SGRQueueGroup *group = [self groupAt:s];
            if (!group.history || !group.tracks.count) continue;
            CGRect head = [table rectForHeaderInSection:s];
            if (CGRectGetMinY(head) - offset >= 0) break;
            CGFloat end = CGRectGetMaxY([table rectForSection:s]) - offset;
            if (end <= 0.5) continue;
            held = s;
            heldHeight = head.size.height;
            heldY = MIN(0, end - heldHeight);
            cut = MAX(0, heldY + heldHeight);
        }
    }
    if (held != NSNotFound) {
        if (!_pinnedHeading) {
            _pinnedHeading = [[SGRQueueMusicHeader alloc] initWithReuseIdentifier:nil];
            _pinnedHeading.layer.zPosition = kPinZ;
        }
        if (_pinnedSection != held) {
            _pinnedSection = held;
            [self configureHeading:_pinnedHeading section:held];
        }
        if (_pinnedHeading.superview != table) [table addSubview:_pinnedHeading];
        _pinnedHeading.hidden = NO;
        _pinnedHeading.frame = CGRectMake(0, offset + heldY, width, heldHeight);
        [_pinnedHeading layoutIfNeeded];
    } else {
        _pinnedHeading.hidden = YES;
    }
    _heldSection = held;
    _cut = cut;
    for (UITableViewCell *cell in table.visibleCells) {
        if (cell != _lifted) cutUnder(cell, table, cut);
    }
    for (NSInteger s = 0; s < table.numberOfSections; s++) {
        UIView *head = [table headerViewForSection:s];
        if (head) [self showHeading:head section:s];
    }
    // zPosition draws them over the rows, but a touch goes by the order of the list's subviews: brought to the front so
    // a tap on a toggle or on History's Clear never reaches the row under it.
    NSArray<UIView *> *subviews = table.subviews;
    BOOL heldShown = _pinnedHeading.superview == table && !_pinnedHeading.hidden;
    NSUInteger count = subviews.count;
    BOOL ordered = heldShown ? count >= 2 && subviews[count - 1] == _pinnedHeading && subviews[count - 2] == controls
                             : subviews.lastObject == controls;
    if (!ordered && !_reordering) {
        [table bringSubviewToFront:controls];
        if (heldShown) [table bringSubviewToFront:_pinnedHeading];
    }
    [CATransaction commit];
}

- (void)showHeading:(UIView *)head section:(NSInteger)section {
    CGFloat alpha = section == _heldSection ? 0 : 1;
    if (head.alpha != alpha) head.alpha = alpha;
    cutUnder(head, self.tableView, _cut);
}

- (void)tableView:(UITableView *)table willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    [self showHeading:view section:section];
}

- (CGFloat)leastOffset {
    return -self.tableView.adjustedContentInset.top;
}

- (void)restoreOffsetY:(CGFloat)y {
    UITableView *table = self.tableView;
    CGFloat maxY = table.contentSize.height + table.adjustedContentInset.bottom - table.bounds.size.height;
    y = MAX([self leastOffset], MIN(maxY, y));
    if (table.contentOffset.y != y) table.contentOffset = CGPointMake(table.contentOffset.x, y);
}

// History opened as far as one screen of it (the rest less the list's height, or the very top when History is shorter).
- (CGFloat)historyOpenOffset {
    CGFloat least = [self leastOffset], rest = [self restOffset];
    return least + MAX(0, (rest - least) - self.tableView.bounds.size.height);
}

// The Music app ticks once a pull has gone kSnapDistance from where it would settle back to.
static const CGFloat kSnapDistance = 200;

- (void)endReturning {
    if (!_returning) return;
    _returning = NO;
    [self applyHeldTracks];
}

- (void)applyHeldTracks {
    NSArray *held = _heldShow;
    _heldShow = nil;
    if (!held) return;
    id (^value)(id) = ^id(id object) { return object == NSNull.null ? nil : object; };
    [self showTracks:value(held[0]) past:value(held[1]) current:value(held[2])];
}

- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)scrollView {
    [self endReturning];
}

// History's song picked: the list glides down to rest, carrying the cover, the title and the toggles back into view.
// At once under Reduce Motion.
- (void)returnToRest {
    UITableView *table = self.tableView;
    CGFloat rest = [self restOffset];
    if (fabs(table.contentOffset.y - rest) < 0.5) return;
    if (!table.window || SGRReduceMotion()) {
        table.contentOffset = CGPointMake(0, rest);
        [self reportScroll];
        return;
    }
    _returning = YES;
    [table setContentOffset:CGPointMake(0, rest) animated:YES];
    // Should UIKit not report the move's end, the reports held are not held for good.
    NSUInteger generation = ++_returnGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (strongSelf && strongSelf->_returnGeneration == generation) [strongSelf endReturning];
    });
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    [self endReturning];
    _dragStart = scrollView.contentOffset.y;
    if (!_feedback) _feedback = [UIImpactFeedbackGenerator new];
    [_feedback prepare];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    [self reportScroll];
    if (!scrollView.tracking) return;
    CGFloat rest = [self restOffset], y = scrollView.contentOffset.y;
    CGFloat pull = _dragStart >= rest ? rest - y : y - [self historyOpenOffset];
    if (pull < kSnapDistance) _hapticArmed = YES;
    else if (_hapticArmed) {
        [_feedback impactOccurred];
        _hapticArmed = NO;
    }
}

// Where a drag lets go, as the Music app decides it: from rest, a flick toward History opens it while the list is above
// rest; from History, a flick back that would reach rest closes it. Without a flick, a pull of kSnapDistance switches,
// a shorter one goes back. A stop inside the room the cover and title stand in goes on past it.
- (void)scrollViewWillEndDragging:(UIScrollView *)scrollView withVelocity:(CGPoint)velocity targetContentOffset:(inout CGPoint *)target {
    if (!target) return;
    CGFloat rest = [self restOffset], open = [self historyOpenOffset], y = scrollView.contentOffset.y;
    CGFloat height = scrollView.bounds.size.height, start = _dragStart, v = velocity.y;
    CGFloat proposed = target->y, t = proposed;
    BOOL fromRest = start >= rest - 0.5, flicked = fabs(v) > 0.01;
    if (fromRest && flicked && v < 0) {
        if (y <= rest) t = open;
    } else if (!fromRest && flicked && v > 0) {
        if (t + height >= rest) t = rest;
    } else if (y < rest - 0.5 && open < y - 0.5) {
        if (fromRest) t = rest - t >= kSnapDistance ? open : rest;
        else t = y - open >= kSnapDistance ? rest : open;
    }
    CGFloat head = self.headHeight;
    if (head > 0 && t > rest + 0.5 && t < rest + head - 0.5) t = rest + head;
    target->y = t;
    scrollView.decelerationRate = fabs(t - proposed) > 0.5 ? UIScrollViewDecelerationRateFast : UIScrollViewDecelerationRateNormal;
}

- (void)setHeadHeight:(CGFloat)headHeight {
    if (fabs(headHeight - _headHeight) < 0.5) return;
    _headHeight = headHeight;
    if (!self.isViewLoaded || _reordering) return;
    [self.tableView reloadData];
    [self placeAtUpcomingForcingLayout:YES];
}

// With no song to come: the message under the toggles, as the list's footer, so it rides with the list and leaves
// History above it alone. Nothing while a song is to come, or while nothing plays at all.
- (void)placeEmpty {
    UITableView *table = self.tableView;
    BOOL shows = !_tracks.count && _current;
    if (table.backgroundView) table.backgroundView = nil;
    if (!shows) {
        if (table.tableFooterView) table.tableFooterView = nil;
        return;
    }
    UIView *footer = table.tableFooterView;
    if (_empty.superview != footer || !footer) {
        footer = [UIView new];
        footer.backgroundColor = UIColor.clearColor;
        [footer addSubview:_empty];
    }
    UIEdgeInsets margins = table.layoutMargins;
    CGFloat width = table.bounds.size.width, textWidth = MAX(1, width - margins.left - margins.right);
    CGFloat height = ceil([_empty sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)].height);
    CGFloat footerHeight = kMusicHeadTop + height + kMusicHeadBottom;
    _empty.frame = CGRectMake(margins.left, kMusicHeadTop, textWidth, height);
    // UITableView sets the footer's origin below the sections and fits its width. Only its height is ours.
    if (table.tableFooterView != footer || footer.bounds.size.height != footerHeight) {
        footer.frame = (CGRect){footer.frame.origin, CGSizeMake(width, footerHeight)};
        table.tableFooterView = footer;
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.tableView.tableFooterView) [self placeEmpty];
    [self placeAtUpcomingForcingLayout:NO];
}

// A move given up on: the next read of its revision is Spotify's word on the queue and a write base again.
- (void)releaseSubmission {
    _submittedKey = nil;
    _submittedUntil = 0;
    _optimisticMove = NO;
}

// Restore the display. A failed read (`retry` NO) keeps the submitted revision, so the old queue still cannot carry
// another move; the deadline (`retry` YES) gives the move up and reads the queue again.
- (void)restorePlayerStateRetrying:(BOOL)retry {
    _optimisticMove = NO;
    _snapshot = nil;
    SPTPlayerState *state = SGPlayerState();
    NSArray *key = reportKey(state);
    _reportedKey = retry || [_submittedKey isEqual:key.firstObject] ? key : nil;
    if (retry) [self releaseSubmission];
    [self showPlayerState:state key:key];
    if (retry && key) [self refreshQueue];
}

- (void)refreshQueue {
    if (![self queueIsVisible]) {
        [self suspendQueue];
        return;
    }
    id<SGRQueuePlayer> player = _reportPlayer;
    if (![player respondsToSelector:@selector(fetchQueue:on:)]) {
        [self restorePlayerStateRetrying:NO];
        return;
    }
    NSUInteger generation = ++_fetchGeneration;
    _fetching = YES;
    NSArray *reported = _reportedKey;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || generation != strongSelf->_fetchGeneration) return;
        if (![strongSelf queueIsVisible]) { [strongSelf suspendQueue]; return; }
        BOOL retry = strongSelf->_optimisticMove || [strongSelf->_submittedKey isEqual:reported.firstObject] ||
            (strongSelf->_reportedKey && ![strongSelf->_reportedKey isEqual:reported]);
        strongSelf->_fetchGeneration++;
        strongSelf->_fetching = NO;
        [strongSelf restorePlayerStateRetrying:retry];
    });
    [player fetchQueue:^(id<SGRQueueSnapshot> queue) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (generation != strongSelf->_fetchGeneration || !strongSelf->_fetching) return;
        if ((id)player != SGPlayer()) { [strongSelf takeState:SGPlayerState()]; return; }
        if (![strongSelf queueIsVisible]) { [strongSelf suspendQueue]; return; }
        strongSelf->_fetching = NO;
        if (strongSelf->_reportedKey != reported) {
            // A newer state is already on screen. Fetch for that report, not the one that just completed.
            strongSelf->_fetchGeneration++;
            if (strongSelf->_reportedKey) [strongSelf refreshQueue];
            return;
        }
        if (![queue respondsToSelector:@selector(nextTracks)] || ![queue respondsToSelector:@selector(prevTracks)] ||
            ![queue respondsToSelector:@selector(track)] ||
            (queue.nextTracks && ![queue.nextTracks isKindOfClass:NSArray.class]) ||
            (queue.prevTracks && ![queue.prevTracks isKindOfClass:NSArray.class]) ||
            (queue.track && ![queue.track isKindOfClass:NSClassFromString(@"SPTPlayerTrack")])) {
            SGLog(@"redesign queue: Spotify's queue read is not the shape expected");
            if (!strongSelf->_submittedKey) strongSelf->_fetchGeneration++;
            [strongSelf restorePlayerStateRetrying:NO];
            return;
        }
        // Spotify can answer the post-drop fetch before applying setQueue. Keep the optimistic rows and leave the deadline
        // armed until a new revision, even if this read looks editable.
        strongSelf->_completedKey = reported;
        if ([strongSelf->_submittedKey isEqual:reported.firstObject]) {
            CFTimeInterval left = strongSelf->_submittedUntil - CACurrentMediaTime();
            if (left > 0) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.05, left) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    typeof(self) laterSelf = weakSelf;
                    if (!laterSelf || generation != laterSelf->_fetchGeneration || ![laterSelf->_submittedKey isEqual:reported.firstObject]) return;
                    if (![laterSelf queueIsVisible]) { [laterSelf suspendQueue]; return; }
                    laterSelf->_fetchGeneration++;
                    laterSelf->_fetching = NO;
                    [laterSelf restorePlayerStateRetrying:YES];
                });
                return;
            }
            // Past the wait the move did not take: this read is the queue as Spotify has it.
            [strongSelf releaseSubmission];
        }
        strongSelf->_fetchGeneration++;
        strongSelf->_snapshot = queue;
        strongSelf->_submittedKey = nil;
        strongSelf->_submittedUntil = 0;
        strongSelf->_optimisticMove = NO;
        [strongSelf noteHistory:queue.prevTracks current:queue.track];
        [strongSelf showTracks:queue.nextTracks past:queue.prevTracks current:queue.track];
        [strongSelf takeState:SGPlayerState()];
    } on:dispatch_get_main_queue()];
}

- (void)playerStateDidReport:(SPTPlayerState *)state {
    if (self.isViewLoaded) [self takeState:state];
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    if (self.isViewLoaded) [self takeState:state];
}

#pragma mark - the covers

// What a row shows until its cover is in, or for a track without one: the shape the cover takes, faintly.
static UIImage *coverPlaceholder(void) {
    static UIImage *placeholder;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGSize size = CGSizeMake(kMusicCoverSide, kMusicCoverSide);
        placeholder = [[[UIGraphicsImageRenderer alloc] initWithSize:size] imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [[UIColor colorWithWhite:1 alpha:0.12] setFill];
            UIRectFill((CGRect){CGPointZero, size});
        }];
    });
    return placeholder;
}

- (void)reconcileArtworkRepainting:(BOOL)repaint {
    if (_reordering || _finishingDrop) return;
    NSMutableDictionary *next = [NSMutableDictionary dictionary];
    NSMutableSet *sources = [NSMutableSet set];
    [_groups enumerateObjectsUsingBlock:^(SGRQueueGroup *group, NSUInteger section, BOOL *stop) {
        [group.tracks enumerateObjectsUsingBlock:^(SPTPlayerTrack *track, NSUInteger row, BOOL *end) {
            NSIndexPath *path = [NSIndexPath indexPathForRow:row inSection:section];
            NSURL *url = coverURL(track);
            NSArray *sourceSize = url ? @[url.absoluteString, @(kMusicCoverSide)] : nil;
            SGRQueueArtwork *descriptor = self->_descriptors[path];
            if (descriptor.occurrence != track || !(descriptor.sourceSize == sourceSize || [sourceSize isEqual:descriptor.sourceSize])) {
                descriptor = [SGRQueueArtwork new];
                descriptor.path = path;
                descriptor.occurrence = track;
                descriptor.sourceSize = sourceSize;
            }
            next[path] = descriptor;
            if (sourceSize) [sources addObject:sourceSize];
        }];
    }];
    _descriptors = next;
    [self stopCoversExcept:sources];
    if (!repaint) return;
    for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
        UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:path];
        if (objc_getAssociatedObject(cell, &kCellArtwork) != next[path]) [self repaintCell:cell atPath:path];
    }
}

- (UIImage *)coverOf:(SGRQueueArtwork *)descriptor forCell:(UITableViewCell *)cell {
    NSArray *key = descriptor.sourceSize;
    if (!key) return nil;
    UIImage *cover = [_covers objectForKey:key];
    if (cover) return cover;
    if (![self queueIsVisible]) return nil;
    SGRQueueCoverRequest *request = _coming[key];
    if (request) {
        [request.cells setObject:descriptor forKey:cell];
        return nil;
    }
    NSURL *url = [NSURL URLWithString:key.firstObject];
    if (!url) return nil;
    request = [SGRQueueCoverRequest new];
    request.cells = [NSMapTable weakToStrongObjectsMapTable];
    [request.cells setObject:descriptor forKey:cell];
    _coming[key] = request;
    __weak SGRQueueCoverRequest *weakRequest = request;
    __weak typeof(self) weakSelf = self;
    request.progress = loadCover(url, ^(UIImage *image) {
        typeof(self) strongSelf = weakSelf;
        SGRQueueCoverRequest *finished = weakRequest;
        if (!strongSelf || !finished || strongSelf->_coming[key] != finished) return;
        [strongSelf->_coming removeObjectForKey:key];
        if (!image) return;
        [strongSelf->_covers setObject:image forKey:key];
        for (UITableViewCell *target in finished.cells) {
            SGRQueueArtwork *bound = [finished.cells objectForKey:target];
            if (objc_getAssociatedObject(target, &kCellArtwork) != bound || strongSelf->_descriptors[bound.path] != bound) continue;
            if (strongSelf->_reordering || ![strongSelf queueIsVisible]) continue;
            NSIndexPath *path = [strongSelf.tableView indexPathForCell:target];
            if ([path isEqual:bound.path] && [strongSelf trackAt:path] == bound.occurrence) [strongSelf repaintCell:target atPath:path];
        }
    });
    return nil;
}

// Cancels the covers on their way for every source but those in `kept` (all of them for nil).
- (void)stopCoversExcept:(NSSet *)kept {
    for (NSArray *source in _coming.allKeys) {
        if ([kept containsObject:source]) continue;
        [_coming[source].progress cancel];
        [_coming removeObjectForKey:source];
    }
}

- (void)repaintCell:(UITableViewCell *)cell atPath:(NSIndexPath *)path {
    if (!cell) return;
    UIListContentConfiguration *content = (id)cell.contentConfiguration;
    if (![content isKindOfClass:UIListContentConfiguration.class]) return;
    SGRQueueArtwork *descriptor = _descriptors[path];
    UIImage *image;
    if (_reordering || _finishingDrop) {
        if (content.image) return;
        image = descriptor.occurrence == [self trackAt:path] && descriptor.sourceSize ? [_covers objectForKey:descriptor.sourceSize] : nil;
    } else {
        objc_setAssociatedObject(cell, &kCellArtwork, descriptor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        image = [self coverOf:descriptor forCell:cell];
    }
    image = image ?: coverPlaceholder();
    if (content.image != image) {
        content.image = image;
        cell.contentConfiguration = content;
    }
}

- (void)repaintVisibleArtwork {
    for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
        [self repaintCell:[self.tableView cellForRowAtIndexPath:path] atPath:path];
    }
}

- (SGRQueueGroup *)groupAt:(NSInteger)section {
    return section >= 0 && section < (NSInteger)_groups.count ? _groups[(NSUInteger)section] : nil;
}

- (SPTPlayerTrack *)trackAt:(NSIndexPath *)path {
    NSArray<SPTPlayerTrack *> *tracks = [self groupAt:path.section].tracks;
    return path.row >= 0 && path.row < (NSInteger)tracks.count ? tracks[(NSUInteger)path.row] : nil;
}

#pragma mark - the rows

- (NSInteger)numberOfSectionsInTableView:(UITableView *)table { return (NSInteger)_groups.count; }

- (void)configureHeading:(SGRQueueMusicHeader *)header section:(NSInteger)section {
    SGRQueueGroup *group = [self groupAt:section];
    header.title.text = group.title;
    header.subtitle.text = group.subtitle;
    header.isAccessibilityElement = NO;
    header.title.accessibilityTraits = UIAccessibilityTraitHeader;
    [header setActionTitle:group.history && group.tracks.count ? @"Clear" : nil];
    __weak typeof(self) weakSelf = self;
    __weak UIButton *button = header.action;
    header.onAction = group.history ? ^{ [weakSelf confirmClearHistoryFrom:button]; } : nil;
    [header setNeedsLayout];
}

- (UIView *)tableView:(UITableView *)table viewForHeaderInSection:(NSInteger)section {
    SGRQueueGroup *group = [self groupAt:section];
    if (group.controls) {
        // Only the room: the toggles are drawn over the list where this stands, held at the top once the list has
        // carried them there.
        UITableViewHeaderFooterView *head = [table dequeueReusableHeaderFooterViewWithIdentifier:@"controls"];
        head.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
        return head;
    }
    if (!group.tracks.count) return nil;
    SGRQueueMusicHeader *header = [table dequeueReusableHeaderFooterViewWithIdentifier:@"heading"];
    [self configureHeading:header section:section];
    return header;
}

- (CGFloat)tableView:(UITableView *)table heightForHeaderInSection:(NSInteger)section {
    SGRQueueGroup *group = [self groupAt:section];
    if (group.controls) return self.headHeight + kMusicControlsHeight + kMusicControlsBelow;
    if (!group.tracks.count) return CGFLOAT_MIN;
    static SGRQueueMusicHeader *measure;
    if (!measure) measure = [[SGRQueueMusicHeader alloc] initWithReuseIdentifier:nil];
    [self configureHeading:measure section:section];
    return [measure heightForWidth:table.bounds.size.width];
}

// History ends clear of the playing song's cover and title under it: 25 pt from the last cover's bottom.
static const CGFloat kMusicHistoryGap = 25;

- (CGFloat)tableView:(UITableView *)table heightForFooterInSection:(NSInteger)section {
    SGRQueueGroup *group = [self groupAt:section];
    if (group.history && group.tracks.count) return kMusicHistoryGap - kMusicRowPad;
    return table.sectionFooterHeight;
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)[self groupAt:section].tracks.count;
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"track"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"track"];
    clearCut(cell);
    // Rows on the sheet's own background at its margin.
    cell.backgroundColor = UIColor.clearColor;
    // Pressed, the Music app's row takes white at 0.05.
    UIView *pressed = [UIView new];
    pressed.backgroundColor = [UIColor colorWithWhite:1 alpha:SGRIncreaseContrast() ? 0.16 : 0.05];
    cell.selectedBackgroundView = pressed;
    SPTPlayerTrack *track = [self trackAt:path];
    NSString *title = track.trackTitle, *artist = track.artistName.length ? track.artistName : nil;
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.text = title;
    content.secondaryText = artist;
    content.textProperties.color = SGRPrimary();
    content.textProperties.numberOfLines = 1;
    content.secondaryTextProperties.color = SGRSecondary();
    content.secondaryTextProperties.numberOfLines = 1;
    content.imageProperties.reservedLayoutSize = CGSizeMake(kMusicCoverSide, kMusicCoverSide);
    content.imageProperties.maximumSize = CGSizeMake(kMusicCoverSide, kMusicCoverSide);
    content.imageProperties.cornerRadius = kMusicCoverRadius;
    content.imageToTextPadding = kMusicCoverGap;
    // The Music app's titles stand 2 pt apart, scaled with the text size.
    content.textToSecondaryTextVerticalPadding = [UIFontMetrics.defaultMetrics scaledValueForValue:2 compatibleWithTraitCollection:cell.traitCollection];
    content.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(kMusicRowPad, kSideMargin, kMusicRowPad, kSideMargin);
    // Its title is Body and the artist under it Footnote, both with tight leading.
    content.textProperties.font = tightFont(UIFontTextStyleBody);
    content.secondaryTextProperties.font = tightFont(UIFontTextStyleFootnote);
    // The grip stands at the margin, under the toggles' trailing edge.
    cell.preservesSuperviewLayoutMargins = NO;
    cell.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, kSideMargin, 0, kSideMargin);
    cell.showsReorderControl = YES;
    cell.contentConfiguration = content;
    [self repaintCell:cell atPath:path];
    cell.isAccessibilityElement = YES;
    cell.accessibilityLabel = artist ? [NSString stringWithFormat:@"%@, %@", title, artist] : title;
    SGRQueueGroup *group = [self groupAt:path.section];
    BOOL playable = group.upcoming || ([self canReplay:group] && [self replayable:track back:NULL]);
    cell.accessibilityTraits = playable ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText;
    cell.selectionStyle = playable ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)tableView:(UITableView *)table willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)path {
    // A row coming on screen under what is held at the top is hidden from its first frame.
    if (cell != _lifted) cutUnder(cell, table, _cut);
    // A prepared cell can return without another cellForRow: (even after its download failed).
    [self repaintCell:cell atPath:path];
}

#pragma mark - moving a song

- (BOOL)tableView:(UITableView *)table canMoveRowAtIndexPath:(NSIndexPath *)path {
    SGRQueueGroup *group = [self groupAt:path.section];
    return !_returning && group.upcoming && group.tracks.count > 1 && (_optimisticMove || queueEditable(_snapshot, _reportPlayer));
}

// Only rows that move take the table's editing mode: their grip, no indent and no delete button.
- (BOOL)tableView:(UITableView *)table canEditRowAtIndexPath:(NSIndexPath *)path {
    return [self tableView:table canMoveRowAtIndexPath:path];
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)table editingStyleForRowAtIndexPath:(NSIndexPath *)path {
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView *)table shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)path {
    return NO;
}

// A song stays among its own: songs queued by hand, the album or playlist's, autoplay's. Moved past its section's end,
// it stops at the end.
- (NSIndexPath *)tableView:(UITableView *)table targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)from
       toProposedIndexPath:(NSIndexPath *)proposed {
    if (proposed.section != from.section) {
        NSInteger last = MAX(0, (NSInteger)[self groupAt:from.section].tracks.count - 1);
        proposed = [NSIndexPath indexPathForRow:proposed.section < from.section ? 0 : last inSection:from.section];
    }
    if ([_dragSource isEqual:from]) _dragDestination = proposed;
    return proposed;
}

// UIKit's own calls around a drag, so a report coming in meanwhile does not reload the list under the finger.
- (void)tableView:(UITableView *)table willBeginReorderingRowAtIndexPath:(NSIndexPath *)path {
    if (_reordering) [self finishReordering:SGRQueueDragReplaced];
    _dragGeneration++;
    _reordering = YES;
    _dragSource = path;
    _dragSnapshot = _snapshot;
    _dragPlayer = _reportPlayer;
    [self lift:[table cellForRowAtIndexPath:path]];
}

- (void)tableView:(UITableView *)table didEndReorderingRowAtIndexPath:(NSIndexPath *)path {
    [self endReordering:SGRQueueDragEnd atPath:path];
}

- (void)tableView:(UITableView *)table didCancelReorderingRowAtIndexPath:(NSIndexPath *)path {
    [self endReordering:SGRQueueDragCancel atPath:path];
}

// The row a finger moves, drawn as the Music app draws its own while it is reordered: white at 0.05 under a black
// shadow of radius 12, opacity 0.3, 1 pt down.
- (void)lift:(UITableViewCell *)cell {
    if (!cell) return;
    clearCut(cell);
    UIView *plate = [UIView new];
    plate.backgroundColor = [UIColor colorWithWhite:1 alpha:0.05];
    plate.layer.shadowColor = UIColor.blackColor.CGColor;
    plate.layer.shadowRadius = 12;
    plate.layer.shadowOpacity = 0.3;
    plate.layer.shadowOffset = CGSizeMake(0, 1);
    plate.layer.masksToBounds = NO;
    cell.backgroundView = plate;
    _lifted = cell;
}

- (void)endReordering:(SGRQueueDragFinish)reason atPath:(NSIndexPath *)path {
    if (![_dragSource isEqual:path] && ![_dragDestination isEqual:path]) return;
    // Finish outside UIKit's delegate stack, including its moveRow callback.
    NSUInteger generation = _dragGeneration;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_dragGeneration == generation) [self finishReordering:reason];
    });
}

- (void)finishReordering:(SGRQueueDragFinish)reason {
    if (!_reordering) return;
    _reordering = NO;
    _dragSource = _dragDestination = nil;
    _dragSnapshot = nil;
    _dragPlayer = nil;
    _lifted.backgroundView = nil;
    _lifted = nil;
    // UIKit can have moved a row even though the snapshot changed and no command was sent.
    BOOL moved = _movedRow;
    if (!moved) _signature = nil;
    _movedRow = NO;
    if (reason == SGRQueueDragDisappear || ![self queueIsVisible]) {
        _signature = nil;
        [self suspendQueue];
        return;
    }
    if (reason == SGRQueueDragReplaced) {
        // UIKit is acquiring the next lift. Leave held rows for its own end.
        _signature = nil;
        return;
    }
    NSArray *before = _signature;
    _finishingDrop = YES;
    [self applyHeldTracks];
    [self takeState:SGPlayerState()];
    if (!_signature) [self showTracks:_tracks past:_past current:_current];
    if (moved && before == _signature) {
        // On a matching presentation UIKit still needs to rematerialize the autoscrolled cells.
        UITableView *table = self.tableView;
        CGFloat y = table.contentOffset.y;
        [table reloadData];
        [table layoutIfNeeded];
        [self restoreOffsetY:y];
        [table layoutIfNeeded];
    }
    _finishingDrop = NO;
    [self reconcileArtworkRepainting:NO];
    [self repaintVisibleArtwork];
    [self reportScroll];
}

- (void)tableView:(UITableView *)table moveRowAtIndexPath:(NSIndexPath *)from toIndexPath:(NSIndexPath *)to {
    // The frozen rows belong to the snapshot at lift. A report, a state-only fallback, or a fetch since then cancels the
    // move; endReordering shows Spotify's authoritative order after UIKit lets go.
    if (!_reordering) {
        // No matching lift (an accessibility move): no known base for this drop.
        if (![self queueIsVisible]) {
            _signature = nil;
            return;
        }
        NSUInteger generation = _dragGeneration;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_dragGeneration || self->_reordering) return;
            if ([self queueIsVisible]) [table reloadData];
            else self->_signature = nil;
        });
        return;
    }
    if (![_dragSource isEqual:from]) return;
    _dragDestination = to;
    if (!_dragSnapshot || _snapshot != _dragSnapshot || _heldShow || _dragPlayer != SGPlayer() || _dragPlayer != _reportPlayer ||
        ![_reportedKey isEqual:reportKey(SGPlayerState())] || !queueEditable(_snapshot, _dragPlayer)) return;
    if ([from isEqual:to] || from.section != to.section) return;
    SGRQueueGroup *group = [self groupAt:from.section];
    NSMutableArray<SPTPlayerTrack *> *tracks = [group.tracks mutableCopy];
    if (from.row >= (NSInteger)tracks.count || to.row >= (NSInteger)tracks.count) return;
    SPTPlayerTrack *moving = tracks[(NSUInteger)from.row];
    [tracks removeObjectAtIndex:(NSUInteger)from.row];
    [tracks insertObject:moving atIndex:(NSUInteger)to.row];
    // Spotify's whole list, the song taken out and put back before the song now after it in its section (or after the
    // one now before it, at the section's end). Songs past the 50 shown keep their places.
    id<SGRQueueSnapshot> snapshot = _snapshot;
    NSMutableArray *next = [snapshot.nextTracks mutableCopy];
    NSUInteger at = [next indexOfObjectIdenticalTo:moving];
    SPTPlayerTrack *after = to.row + 1 < (NSInteger)tracks.count ? tracks[(NSUInteger)to.row + 1] : nil;
    SPTPlayerTrack *before = to.row > 0 ? tracks[(NSUInteger)to.row - 1] : nil;
    NSUInteger place = NSNotFound;
    if (at != NSNotFound) {
        [next removeObjectAtIndex:at];
        if (after) place = [next indexOfObjectIdenticalTo:after];
        else if (before) {
            place = [next indexOfObjectIdenticalTo:before];
            if (place != NSNotFound) place++;
        }
    }
    if (place == NSNotFound || place > next.count) return;
    [next insertObject:moving atIndex:place];
    _tracks = queueTracks(next, kMaxRows, NO);
    _groups = [self musicGroups];
    _movedRow = YES;
    _submittedKey = _reportedKey.firstObject;
    _submittedUntil = CACurrentMediaTime() + kSubmittedWait;
    _optimisticMove = YES;
    _snapshot = nil;
    _signature = [self signature];
    NSArray *submitted = _reportedKey;
    NSUInteger generation = _fetchGeneration;
    sendMove(_dragPlayer, snapshot, next);
    SGLog(@"redesign queue: moved a song, sent %lu songs to come", (unsigned long)next.count);
    // A queue command can be rejected without changing the reported revision: reconcile from a fresh read in that case
    // too. Until it arrives the grips stay drawn but no lift has a write base.
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (strongSelf && strongSelf->_fetchGeneration == generation && !strongSelf->_fetching &&
            strongSelf->_submittedKey == submitted.firstObject && strongSelf->_reportedKey == submitted) [strongSelf refreshQueue];
    });
}

#pragma mark - picking a song

- (BOOL)canReplay:(SGRQueueGroup *)group {
    return group.history && [SGPlayer() respondsToSelector:NSSelectorFromString(@"skipToPreviousTrackWithOptions:track:")] &&
        [NSClassFromString(@"SPTSkipPrevOptions") instancesRespondToSelector:NSSelectorFromString(@"setOverrideRestrictions:")];
}

// What Spotify can play for a row of History: the song in its own History, gone back to (`back`), or, for a row only
// the page keeps (a carry), the song among those to come, skipped ahead to. Nil when Spotify has it in neither.
- (SPTPlayerTrack *)replayable:(SPTPlayerTrack *)track back:(BOOL *)back {
    if (back) *back = NO;
    if (!track) return nil;
    NSArray<SPTPlayerTrack *> *past = queueTracks(_past, NSUIntegerMax, YES);
    NSUInteger at = [past indexOfObjectIdenticalTo:track];
    if (at == NSNotFound) at = lastIndexOf(past, track);
    if (at != NSNotFound) {
        if (back) *back = YES;
        return past[at];
    }
    if (![SGPlayer() respondsToSelector:@selector(skipToNextTrackWithOptions:track:)]) return nil;
    NSString *key = historyKey(track), *uri = SGURIString(track.URI);
    NSUInteger byURI = NSNotFound;
    for (NSUInteger i = 0; i < _tracks.count; i++) {
        if (_tracks[i] == track || (key && [historyKey(_tracks[i]) isEqualToString:key])) return _tracks[i];
        if (byURI == NSNotFound && uri.length && [SGURIString(_tracks[i].URI) isEqualToString:uri]) byURI = i;
    }
    return byURI == NSNotFound ? nil : _tracks[byURI];
}

- (void)hideFromHistory:(NSArray<SPTPlayerTrack *> *)tracks {
    for (SPTPlayerTrack *track in tracks) {
        NSString *key = historyKey(track);
        if (!key) continue;
        [_hiddenHistory removeObject:key];
        [_hiddenHistory addObject:key];
    }
    while (_hiddenHistory.count > kHistoryRows + kMaxRows) [_hiddenHistory removeObjectAtIndex:0];
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    SPTPlayerTrack *track = [self trackAt:path];
    SGRQueueGroup *group = [self groupAt:path.section];
    if (!track) return;
    id<SPTPlayer> player = SGPlayer();
    if ([self canReplay:group]) {
        BOOL back = NO;
        SPTPlayerTrack *spotify = [self replayable:track back:&back];
        if (!spotify) return;
        [self carryHistoryTo:spotify replaying:track];
        [self returnToRest];
        if (back) {
            [self replay:spotify];
        } else {
            // Kept by the page only, the song is among the songs to come: played as a pick of it, the songs before it left
            // out of History.
            NSUInteger at = [_tracks indexOfObjectIdenticalTo:spotify];
            if (at != NSNotFound && at > 0) [self hideFromHistory:[_tracks subarrayWithRange:NSMakeRange(0, at)]];
            [player skipToNextTrackWithOptions:nil track:spotify];
        }
        return;
    }
    if (!group.upcoming || ![player respondsToSelector:@selector(skipToNextTrackWithOptions:track:)]) return;
    // The Music app plays the picked song next and drops the ones before it; Spotify keeps them as played, so History
    // leaves them out.
    NSUInteger at = [_tracks indexOfObjectIdenticalTo:track];
    if (at != NSNotFound && at > 0) [self hideFromHistory:[_tracks subarrayWithRange:NSMakeRange(0, at)]];
    [self carryHistoryTo:track replaying:nil];
    // Picked with History pulled down: the list glides back to rest at the tap, and the change is shown from there.
    if (self.tableView.contentOffset.y < [self restOffset] - 1.5) [self returnToRest];
    [player skipToNextTrackWithOptions:nil track:track];
}

// A song of History played again, the way Spotify's previous button goes back to one (-[SPTEsperantoPlayer
// skipToPreviousTrackWithOptions:track:]): with its restrictions overridden and no seek. Spotify rewinds its History to
// the song, the songs after it going back to come; the page's History keeps them (carryHistoryTo:replaying:).
- (void)replay:(SPTPlayerTrack *)track {
    id options = [NSClassFromString(@"SPTSkipPrevOptions") new];
    ((void (*)(id, SEL, BOOL))objc_msgSend)(options, NSSelectorFromString(@"setOverrideRestrictions:"), YES);
    ((id (*)(id, SEL, id, id))objc_msgSend)(SGPlayer(), NSSelectorFromString(@"skipToPreviousTrackWithOptions:track:"), options, track);
}

// The Music app asks before History goes.
- (void)confirmClearHistoryFrom:(UIView *)source {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:nil
        message:@"Hide the history shown on this page? Your Spotify history and upcoming songs won't change."
        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Clear" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) { [weakSelf clearHistory]; }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    UIView *anchor = source.window ? source : self.view;
    alert.popoverPresentationController.sourceView = anchor;
    alert.popoverPresentationController.sourceRect = anchor.bounds;
    SGPresentDark(alert);
    [self presentViewController:alert animated:YES completion:nil];
}

// Filter the displayed history window; do not backfill it with older tracks or submit a queue to Spotify.
- (void)clearHistory {
    [self hideFromHistory:_history];
    // Before the song picked plays, the song still playing has not reached History yet: it is kept for when it does.
    if (_carry) _carry = _carryPhase == 0 ? queueTracks(_carryFrom ? @[_carryFrom] : @[], 1, YES) : @[];
    if (!_heldShow) [self showTracks:_tracks past:@[] current:_current];
}

@end

#pragma mark - the toggles

// The toggles over the queue, the way the Music app draws its buttons: equal widths 13 pt apart, each a capsule. Off,
// the capsule is the label color at 0.08 with the glyph in the label color; on, the capsule is the label color at 0.45
// with the glyph cut out of it, so the backdrop shows through. One the player cannot change keeps the faint capsule and
// its glyph goes to 0.08, 0.15 under Increase Contrast.
static const CGFloat kToggleGap = 13;
static const CGFloat kToggleOnAlpha = 0.45, kToggleOffAlpha = 0.08;
static const CGFloat kToggleDisabledGlyph = 0.08, kToggleDisabledGlyphContrast = 0.15;
// The list fades toward the sheet's bottom edge over its last 16 pt.
static const CGFloat kListFadeBottom = 16;

@interface SGRQueueToggle : UIControl
@property (nonatomic, copy) NSString *symbol;
// A tap opens this menu instead of calling onTap (the sleep timer's).
@property (nonatomic, copy) UIMenu *(^menu)(void);
@property (nonatomic) BOOL on;
@property (nonatomic, copy) void (^onTap)(void);
- (instancetype)initWithSymbol:(NSString *)symbol title:(NSString *)title;
- (void)setOn:(BOOL)on animated:(BOOL)animated;
@end

@implementation SGRQueueToggle {
    UIImageView *_plate;
    SGRGlyphView *_glyph;
    NSArray *_drawn;
}

- (instancetype)initWithSymbol:(NSString *)symbol title:(NSString *)title {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _symbol = [symbol copy];
    _plate = [UIImageView new];
    _plate.userInteractionEnabled = NO;
    UIFont *font = cappedFont(UIFontTextStyleCallout, UIFontWeightRegular, UIContentSizeCategoryExtraExtraExtraLarge);
    _glyph = [[SGRGlyphView alloc] initWithSymbol:symbol pointSize:font.pointSize weight:UIImageSymbolWeightRegular];
    _glyph.tintColor = SGRPrimary();
    _glyph.userInteractionEnabled = NO;
    [self addSubview:_plate];
    [self addSubview:_glyph];
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = title;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.showsLargeContentViewer = YES;
    self.largeContentTitle = title;
    self.largeContentImage = _glyph.image;
    [self addInteraction:[UILargeContentViewerInteraction new]];
    [self addTarget:self action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];
    return self;
}

- (void)tapped {
    if (self.onTap) self.onTap();
}

- (void)setSymbol:(NSString *)symbol {
    if ([symbol isEqualToString:_symbol]) return;
    _symbol = [symbol copy];
    [_glyph setSymbol:symbol animated:self.window != nil];
    self.largeContentImage = _glyph.image;
    [self setNeedsLayout];
}

- (void)setMenu:(UIMenu *(^)(void))menu {
    _menu = [menu copy];
    self.contextMenuInteractionEnabled = menu != nil;
    self.showsMenuAsPrimaryAction = menu != nil;
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction configurationForMenuAtLocation:(CGPoint)location {
    UIMenu *(^menu)(void) = self.menu;
    if (!menu) return nil;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) { return menu(); }];
}

- (void)setOn:(BOOL)on {
    [self setOn:on animated:NO];
}

- (void)setOn:(BOOL)on animated:(BOOL)animated {
    if (on == _on) return;
    _on = on;
    self.accessibilityTraits = UIAccessibilityTraitButton | (on ? UIAccessibilityTraitSelected : 0) | (self.enabled ? 0 : UIAccessibilityTraitNotEnabled);
    if (!animated || SGRReduceMotion() || !self.window) {
        [self setNeedsLayout];
        return;
    }
    [UIView transitionWithView:self duration:SGRCrossfade options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{ [self setNeedsLayout]; [self layoutIfNeeded]; } completion:nil];
}

// Pressed, the toggle dims to 0.6 as the Music app's buttons do.
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    CGFloat alpha = highlighted && self.enabled ? 0.6 : 1;
    SGRAnimate(highlighted ? SGRMotionRespond : SGRMotionFade, ^{ self.alpha = alpha; }, nil);
}

- (void)setEnabled:(BOOL)enabled {
    BOOL changed = enabled != self.enabled;
    [super setEnabled:enabled];
    self.accessibilityTraits = (self.accessibilityTraits & ~UIAccessibilityTraitNotEnabled) | (enabled ? 0 : UIAccessibilityTraitNotEnabled);
    if (!changed) return;
    if (!self.window || SGRReduceMotion()) {
        [self setNeedsLayout];
        return;
    }
    [UIView transitionWithView:self duration:SGRCrossfade options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{ [self setNeedsLayout]; [self layoutIfNeeded]; } completion:nil];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self setNeedsLayout];
}

// The capsule as an image: its fill, and while on, the glyph's shape out of it.
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    _plate.frame = bounds;
    [_glyph sizeToFit];
    _glyph.center = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    BOOL on = _on && self.enabled;
    UIColor *label = SGRPrimary();
    _glyph.tintColor = on ? UIColor.clearColor
                     : self.enabled ? label
                     : [label colorWithAlphaComponent:SGRIncreaseContrast() ? kToggleDisabledGlyphContrast : kToggleDisabledGlyph];
    CGFloat alpha = on ? kToggleOnAlpha : kToggleOffAlpha;
    NSArray *drawn = @[NSStringFromCGSize(bounds.size), _symbol ?: @"", @(on), @(alpha), @(self.traitCollection.displayScale)];
    if ([drawn isEqual:_drawn] || bounds.size.width < 1 || bounds.size.height < 1) return;
    _drawn = drawn;
    UIImage *glyph = on ? [_glyph.image imageWithTintColor:UIColor.blackColor renderingMode:UIImageRenderingModeAlwaysOriginal] : nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat formatForTraitCollection:self.traitCollection];
    _plate.image = [[[UIGraphicsImageRenderer alloc] initWithSize:bounds.size format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [[label colorWithAlphaComponent:alpha] setFill];
        [[UIBezierPath bezierPathWithRoundedRect:(CGRect){CGPointZero, bounds.size} cornerRadius:bounds.size.height / 2] fill];
        if (!glyph) return;
        // drawInRect:blendMode:alpha:, not drawInRect:, which draws in the normal mode whatever the context's is.
        CGSize size = glyph.size;
        [glyph drawInRect:CGRectMake((bounds.size.width - size.width) / 2, (bounds.size.height - size.height) / 2, size.width, size.height)
                blendMode:kCGBlendModeDestinationOut alpha:1];
    }];
}

@end

#pragma mark - the page

// Whether the player's restrictions say no to `name` (-[SPTPlayerRestrictions disallowTogglingShuffle] and the like),
// read from the state Spotify reported. With them up Spotify drops the command, so the toggle is dimmed.
static BOOL restricted(SPTPlayerState *state, NSString *name) {
    id restrictions = queueValue(state, @"restrictions");
    SEL selector = NSSelectorFromString(name);
    if (![restrictions respondsToSelector:selector]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(restrictions, selector);
}

// Spotify's Repeat button's next mode: off, then the playlist or album, then the track, then off again.
static void advanceRepeat(id<SPTPlayer> player, SPTPlayerOptions *options) {
    if (![player respondsToSelector:@selector(setRepeatingTrack:)] || ![player respondsToSelector:@selector(setRepeatingContext:)]) return;
    if (options.repeatingTrack) {
        [player setRepeatingTrack:NO];
        [player setRepeatingContext:NO];
    } else if (options.repeatingContext) {
        [player setRepeatingTrack:YES];
    } else {
        [player setRepeatingContext:YES];
    }
}

@interface SGRQueuePageView : UIView
@property (nonatomic, copy) void (^visibilityChanged)(void);
@end

@implementation SGRQueuePageView
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.visibilityChanged) self.visibilityChanged();
}

- (void)setHidden:(BOOL)hidden {
    BOOL changed = self.hidden != hidden;
    [super setHidden:hidden];
    if (changed && self.visibilityChanged) self.visibilityChanged();
}
@end

// The toggles and the list under them, the list faded at its bottom edge.
@interface SGRPlayerQueuePageController : UIViewController <SGPlayerStateObserver>
- (void)setHeadHeight:(CGFloat)height scrolled:(void (^)(CGFloat shift))scrolled;
@end

@implementation SGRPlayerQueuePageController {
    CGFloat _headHeight;
    void (^_scrolled)(CGFloat shift);
    SGRQueueToggle *_shuffle, *_repeat, *_sleep;
    UIStackView *_toggles;
    UIView *_holder;
    CAGradientLayer *_fade;
    SGRPlayerQueueController *_list;
    BOOL _needsOptionsSync;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)loadView {
    SGRQueuePageView *view = [SGRQueuePageView new];
    __weak typeof(self) weakSelf = self;
    view.visibilityChanged = ^{ [weakSelf pageVisibilityChanged]; };
    self.view = view;
}

- (void)pageVisibilityChanged {
    [_list updateQueueVisibility];
    if (queueViewIsVisible(self.viewIfLoaded)) [self syncOptionsIfNeeded];
    else _needsOptionsSync = YES;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    self.view.accessibilityIdentifier = @"sigma.player.queue.page";
    _shuffle = [[SGRQueueToggle alloc] initWithSymbol:@"shuffle" title:@"Shuffle"];
    _shuffle.onTap = ^{
        id<SPTPlayer> player = (id<SPTPlayer>)SGPlayer();
        if ([player respondsToSelector:@selector(setShufflingContext:)]) [player setShufflingContext:!SGPlayerState().options.shufflingContext];
    };
    _repeat = [[SGRQueueToggle alloc] initWithSymbol:@"repeat" title:@"Repeat"];
    _repeat.onTap = ^{ advanceRepeat((id<SPTPlayer>)SGPlayer(), SGPlayerState().options); };
    __weak typeof(self) weakSelf = self;
    // The Music app's third is Autoplay, which Spotify keeps in its core settings with no call an app's code can make. In
    // its place the mod's own control of what plays on: the sleep timer (Shared/Player/SleepTimer.h), on while one is
    // set, its choices in a menu.
    _sleep = [[SGRQueueToggle alloc] initWithSymbol:@"moon.zzz" title:@"Sleep Timer"];
    _sleep.menu = ^UIMenu *{ return [weakSelf sleepMenu]; };
    _toggles = [[UIStackView alloc] initWithArrangedSubviews:@[_shuffle, _repeat, _sleep]];
    _toggles.axis = UILayoutConstraintAxisHorizontal;
    _toggles.distribution = UIStackViewDistributionFillEqually;
    _toggles.spacing = kToggleGap;
    _holder = [UIView new];
    _fade = [CAGradientLayer layer];
    _fade.colors = @[(id)UIColor.blackColor.CGColor, (id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor];
    _holder.layer.mask = _fade;
    _list = [SGRPlayerQueueController new];
    // The toggles ride in the list, under the room the cover and title stand in.
    _list.controls = _toggles;
    _list.visibilityChanged = ^{ [weakSelf syncOptionsIfNeeded]; };
    _list.headHeight = _headHeight;
    _list.scrolled = _scrolled;
    [self addChildViewController:_list];
    [_holder addSubview:_list.view];
    [_list didMoveToParentViewController:self];
    [self.view addSubview:_holder];
    [self showOptions:NO];
    SGAddPlayerStateObserver(self);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resumeOptions) name:UIApplicationDidBecomeActiveNotification object:nil];
}

- (void)resumeOptions {
    [self showOptions:NO];
}

- (void)syncOptionsIfNeeded {
    if (_needsOptionsSync) [self showOptions:NO];
}

- (void)viewIsAppearing:(BOOL)animated {
    [super viewIsAppearing:animated];
    [self syncOptionsIfNeeded];
}

// The sleep timer's choices, the one set checked: the Live Activity's (Shared/LiveActivity), Off while one is set.
- (UIMenu *)sleepMenu {
    SGSleepTimerMode mode = SGSleepTimerCurrentMode();
    __weak typeof(self) weakSelf = self;
    UIAction *(^choice)(NSString *, SGSleepTimerMode, NSTimeInterval, BOOL) = ^UIAction *(NSString *title, SGSleepTimerMode set, NSTimeInterval seconds, BOOL on) {
        UIAction *action = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(UIAction *a) {
            SGSetSleepTimer(set, seconds);
            [weakSelf showOptions:YES];
        }];
        action.state = on ? UIMenuElementStateOn : UIMenuElementStateOff;
        return action;
    };
    NSMutableArray<UIMenuElement *> *times = [NSMutableArray array];
    for (NSNumber *minutes in @[@15, @30, @45, @60]) {
        [times addObject:choice([NSString stringWithFormat:@"%ld min", (long)minutes.integerValue], SGSleepTimerAtTime, minutes.integerValue * 60, NO)];
    }
    NSArray<UIMenuElement *> *ends = @[
        choice(@"End of Song", SGSleepTimerEndOfTrack, 0, mode == SGSleepTimerEndOfTrack),
        choice(@"End of Album or Playlist", SGSleepTimerEndOfAlbum, 0, mode == SGSleepTimerEndOfAlbum),
    ];
    NSMutableArray<UIMenuElement *> *children = [NSMutableArray array];
    if (mode != SGSleepTimerOff) {
        UIAction *off = choice(@"Off", SGSleepTimerOff, 0, NO);
        off.attributes = UIMenuElementAttributesDestructive;
        [children addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[off]]];
    }
    [children addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:ends]];
    [children addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:times]];
    NSString *title = @"Sleep Timer";
    NSDate *end = SGSleepTimerEnd();
    if (mode == SGSleepTimerAtTime && end) {
        NSDateComponentsFormatter *left = [NSDateComponentsFormatter new];
        left.allowedUnits = NSCalendarUnitHour | NSCalendarUnitMinute;
        left.unitsStyle = NSDateComponentsFormatterUnitsStyleAbbreviated;
        NSString *remaining = [left stringFromTimeInterval:MAX(60, end.timeIntervalSinceNow)];
        if (remaining) title = [NSString stringWithFormat:@"Sleep Timer, %@ left", remaining];
    }
    return [UIMenu menuWithTitle:title children:children];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self syncOptionsIfNeeded];
    CGRect bounds = self.view.bounds;
    if (!CGRectEqualToRect(_holder.frame, bounds)) _holder.frame = bounds;
    _list.view.frame = _holder.bounds;
    CGFloat height = MAX(1, bounds.size.height);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fade.frame = _holder.bounds;
    _fade.locations = @[@0, @(MAX(0.5, 1 - kListFadeBottom / height)), @1];
    [CATransaction commit];
}

// Shuffle and repeat as the player reports them, repeat with its 1 while it repeats the song, the sleep timer while one
// is set. Dimmed with nothing to play, or where Spotify does not allow the change.
- (void)showOptions:(BOOL)animated {
    if (!queueViewIsVisible(self.viewIfLoaded)) {
        _needsOptionsSync = YES;
        return;
    }
    _needsOptionsSync = NO;
    SPTPlayerState *state = SGPlayerState();
    SPTPlayerOptions *options = state.options;
    BOOL playable = state.track != nil, track = options.repeatingTrack, context = options.repeatingContext;
    animated = animated && self.view.window;
    [_shuffle setOn:options.shufflingContext animated:animated];
    [_repeat setOn:track || context animated:animated];
    _repeat.symbol = track ? @"repeat.1" : @"repeat";
    _shuffle.accessibilityValue = options.shufflingContext ? @"On" : @"Off";
    _repeat.accessibilityValue = track ? @"One" : context ? @"All" : @"Off";
    BOOL sleeping = SGSleepTimerCurrentMode() != SGSleepTimerOff;
    [_sleep setOn:sleeping animated:animated];
    _sleep.accessibilityValue = sleeping ? @"On" : @"Off";
    BOOL shuffles = playable && !restricted(state, @"disallowTogglingShuffle");
    // Repeat goes off, then the context, then the song: usable while any step of it is.
    BOOL repeats = playable && !(restricted(state, @"disallowTogglingRepeatContext") && restricted(state, @"disallowTogglingRepeatTrack"));
    if (_shuffle.enabled != shuffles) _shuffle.enabled = shuffles;
    if (_repeat.enabled != repeats) _repeat.enabled = repeats;
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    [self showOptions:YES];
}

// Repeat is not among what a change is reported for: every report is looked at.
- (void)playerStateDidReport:(SPTPlayerState *)state {
    [self showOptions:YES];
}

- (void)setHeadHeight:(CGFloat)height scrolled:(void (^)(CGFloat shift))scrolled {
    _headHeight = height;
    _scrolled = [scrolled copy];
    if (!self.isViewLoaded) return;
    _list.scrolled = _scrolled;
    _list.headHeight = height;
    [_list goToRest];
}

@end

#pragma mark - the sheet

// The room at the top of the sheet: under the grabber, the playing song's cover, then the toggles kQueueTop under it.
static const CGFloat kHeadTop = 24, kHeadCover = 64, kHeadGap = 12, kQueueTop = 16;
// The cover and title fade over this much as the list carries them off, up or down.
static const CGFloat kRideFade = 40;

// The playing song's cover, title and artist, as the Music app's queue shows them over its list (Retrine drew the
// player's own thumbnail there).
@interface SGRQueueHead : UIView <SGPlayerStateObserver>
@end

@implementation SGRQueueHead {
    UIImageView *_cover;
    UILabel *_title, *_artist;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitStaticText;
    _cover = [UIImageView new];
    _cover.contentMode = UIViewContentModeScaleAspectFill;
    _cover.clipsToBounds = YES;
    _cover.layer.cornerRadius = SGRRadiusThumb;
    _cover.layer.cornerCurve = kCACornerCurveContinuous;
    _cover.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    _title = [UILabel new];
    _title.textColor = SGRPrimary();
    _artist = [UILabel new];
    _artist.textColor = SGRSecondary();
    for (UIView *view in @[_cover, _title, _artist]) [self addSubview:view];
    [self takeFonts];
    [self playerStateDidChange:SGPlayerState()];
    [self artworkChanged];
    SGAddPlayerStateObserver(self);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(artworkChanged) name:SGRNowPlayingArtworkDidChangeNotification object:nil];
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)takeFonts {
    _title.font = cappedFont(UIFontTextStyleHeadline, UIFontWeightSemibold, UIContentSizeCategoryExtraExtraExtraLarge);
    _artist.font = cappedFont(UIFontTextStyleSubheadline, UIFontWeightRegular, UIContentSizeCategoryExtraExtraExtraLarge);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self takeFonts];
    [self setNeedsLayout];
}

- (void)artworkChanged {
    UIImage *artwork = SGRNowPlayingArtwork(NULL, NULL);
    if (_cover.image != artwork) _cover.image = artwork;
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    NSString *title = state.track.trackTitle, *artist = state.track.artistName;
    if (![_title.text isEqualToString:title ?: @""] || ![_artist.text isEqualToString:artist ?: @""]) {
        _title.text = title;
        _artist.text = artist;
        self.accessibilityLabel = artist.length ? [NSString stringWithFormat:@"%@, %@", title ?: @"", artist] : title;
        [self setNeedsLayout];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width;
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    _cover.frame = CGRectMake(rtl ? width - kSideMargin - kHeadCover : kSideMargin, kHeadTop, kHeadCover, kHeadCover);
    CGFloat textX = kSideMargin + kHeadCover + kHeadGap, textWidth = MAX(0, width - textX - kSideMargin);
    CGFloat titleHeight = ceil(_title.font.lineHeight), artistHeight = _artist.text.length ? ceil(_artist.font.lineHeight) : 0;
    CGFloat top = kHeadTop + round((kHeadCover - titleHeight - artistHeight) / 2);
    CGFloat x = rtl ? kSideMargin : textX;
    _title.frame = CGRectMake(x, top, textWidth, titleHeight);
    _artist.frame = CGRectMake(x, top + titleHeight, textWidth, artistHeight);
    _title.textAlignment = _artist.textAlignment = rtl ? NSTextAlignmentRight : NSTextAlignmentLeft;
}

@end

// The sheet: the page filling it, the head over the page's room, riding with the list.
@interface SGRQueueSheetController : UIViewController
@end

@implementation SGRQueueSheetController {
    SGRPlayerQueuePageController *_page;
    SGRQueueHead *_head;
    CGFloat _shift;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.accessibilityIdentifier = @"sigma.player.queue.sheet";
    // From iOS 26 the sheet is Liquid Glass the system draws; a fill here would cover it. Below it, the redesign's black.
    if (@available(iOS 26.0, *)) self.view.backgroundColor = UIColor.clearColor;
    else self.view.backgroundColor = UIColor.blackColor;
    _page = [SGRPlayerQueuePageController new];
    [self addChildViewController:_page];
    [self.view addSubview:_page.view];
    [_page didMoveToParentViewController:self];
    _head = [SGRQueueHead new];
    [self.view addSubview:_head];
    __weak typeof(self) weakSelf = self;
    [_page setHeadHeight:kHeadTop + kHeadCover + kQueueTop scrolled:^(CGFloat shift) { [weakSelf rideBy:shift]; }];
}

- (void)rideBy:(CGFloat)shift {
    _shift = shift;
    [self placeHead];
}

// The head moves with the list (shift is positive as it scrolls up) and fades over kRideFade as it leaves: up past the
// sheet's top, or down toward its bottom with History pulled open.
- (void)placeHead {
    CGFloat head = kHeadTop + kHeadCover + kQueueTop, height = self.view.bounds.size.height;
    CGFloat alpha = _shift > 0 ? 1 - _shift / kRideFade : 1 - (-_shift - (height - head - kRideFade)) / kRideFade;
    _head.alpha = MAX(0, MIN(1, alpha));
    _head.transform = CGAffineTransformMakeTranslation(0, -_shift);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    _page.view.frame = bounds;
    // Where the list's top is at rest: under the safe area the table insets itself by.
    _head.transform = CGAffineTransformIdentity;
    _head.frame = CGRectMake(0, self.view.safeAreaInsets.top, bounds.size.width, kHeadTop + kHeadCover + kQueueTop);
    [self placeHead];
}

@end

#pragma mark - opening it

// The controller on top in `from`'s window, through whatever is presented over it; the key window's without one.
static UIViewController *topIn(UIView *from) {
    UIViewController *top = from.window.rootViewController;
    if (!top) return SGTopController();
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    return top;
}

void SGRPlayerShowMusicQueue(UIView *from) {
    UIViewController *top = topIn(from);
    if (!top || [top isKindOfClass:SGRQueueSheetController.class] || top.isBeingPresented) return;
    SGRQueueSheetController *sheet = [SGRQueueSheetController new];
    sheet.modalPresentationStyle = UIModalPresentationPageSheet;
    // Outside Spotify's navigation stacks glass takes the system's appearance: held dark, as every pane of the mod's.
    SGPresentDark(sheet);
    UISheetPresentationController *presentation = sheet.sheetPresentationController;
    presentation.detents = @[UISheetPresentationControllerDetent.largeDetent];
    presentation.prefersGrabberVisible = YES;
    [top presentViewController:sheet animated:YES completion:nil];
}

static char kQueueTakeKey;

// Spotify's queue button with the mod's own over it, which opens the Music app's queue instead. Spotify's button is
// left in place, drawn as it was; ours takes its touches and its place for VoiceOver.
void SGRPlayerTakeQueueButton(UIView *queue) {
    if (!SGRPlayerMusicQueueOn() || !queue) return;
    UIButton *take = objc_getAssociatedObject(queue, &kQueueTakeKey);
    if (!take) {
        take = [UIButton buttonWithType:UIButtonTypeCustom];
        take.accessibilityLabel = @"Queue";
        take.accessibilityIdentifier = @"sigma.player.queue.button";
        take.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [take addAction:[UIAction actionWithHandler:^(UIAction *action) { SGRPlayerShowMusicQueue((UIView *)action.sender); }]
       forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(queue, &kQueueTakeKey, take, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (take.superview != queue) [queue addSubview:take];
    if (queue.subviews.lastObject != take) [queue bringSubviewToFront:take];
    if (!CGRectEqualToRect(take.frame, queue.bounds)) take.frame = queue.bounds;
    // Spotify's would be read out in place of ours and open its own screen when activated.
    if (queue.isAccessibilityElement) queue.isAccessibilityElement = NO;
}
