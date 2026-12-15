// Player redesign: nothing is kept under the player. Every card (about the artist, videos, SongDNA,
// events, explore, credits, merch, the lyrics card, anything Spotify adds later) reports no height, so
// the list closes up around it and the player is one screen; PlayerScroll.x closes off the gaps the
// list leaves between them, and the lyrics come to the player itself (PlayerLyrics.x) instead of
// waiting on a card below it.
//
// A block on everything rather than a list of what to drop: the server decides which cards a track
// gets, and a new kind should not turn up under a redesigned player. The collapse is the one
// Native/Player/PlayerDeclutter.x has shipped.
//
// Tree (trees/clean/player/01.txt:385, lyrics/01.txt:996-999): every card is an Element_List.CollectionViewCell
// whose first subview is an ElementContentView naming NowPlaying_ScrollAPI, then an ElementView, then
// the card's own root: CreatorBiographyCardLayout, song-dna-npv-card, Lyrics_CardElementImpl.CardView
// id=lyrics-card-view and so on (all ten player snapshots). The cells of lists inside a card
// (WatchFeed's) name WatchFeed_ComponentAPI instead, so they are left to their card.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Player.h"
#import "Shared/Player/PlayerSettings.h"
#import "Shared/Player/PlayerState.h"

// Whether the cell's content is the player's card list, remembered per content class.
static BOOL isPlayerCard(UIView *content) {
    static NSMutableSet<Class> *yes, *no;
    if (!yes) {
        yes = [NSMutableSet set];
        no = [NSMutableSet set];
    }
    Class cls = object_getClass(content);
    if (!cls || [no containsObject:cls]) return NO;
    if ([yes containsObject:cls]) return YES;
    BOOL player = [NSStringFromClass(cls) containsString:@"NowPlaying_ScrollAPI"];
    [(player ? yes : no) addObject:cls];
    return player;
}

static char kCollapsedKey;

// A card's cell is 0 tall, but what it holds keeps the height it measured at, hidden and cut off by the cell. Squeezed
// to 0 with the cell, Spotify's card content breaks its required constraints on every layout pass, which held the main
// thread for a second or more while the first cards of a launch loaded, so the player's opening stuck (the log:
// every open past 1.4 s had its cards collapse in the middle of it, none of the others did). Home's sections had the
// same (HomeSections.x).
static void collapse(UIView *cell, UIView *content, CGFloat natural) {
    objc_setAssociatedObject(cell, &kCollapsedKey, @(natural), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (content.autoresizingMask & UIViewAutoresizingFlexibleHeight) content.autoresizingMask &= ~UIViewAutoresizingFlexibleHeight;
    CGRect frame = CGRectMake(0, 0, cell.bounds.size.width, natural);
    // Never in an animation: Spotify's animated layout changes lay these cells out inside one, and a frame set there makes
    // UIKit lay the card's whole content out first, hidden as it is. That held the main thread for the 10 s the watchdog
    // allows (two crash reports, 2026-10-12, both in an animated layout change of the list).
    if (!CGRectEqualToRect(content.frame, frame)) [UIView performWithoutAnimation:^{ content.frame = frame; }];
    if (!content.hidden) content.hidden = YES;
    if (!cell.clipsToBounds) cell.clipsToBounds = YES;
}

// With a music video on, Spotify lays the list out again whenever its cards change height, and a card folded to 0 changes
// it on every one of those passes, so the main thread never got out (device 9.2.6: switching back to a video and full
// screen froze; with no folding, test build 10, neither did). Then the cards keep their height with nothing drawn.
static void unfold(UIView *cell, UIView *content) {
    static BOOL logged;
    if (!logged) {
        logged = YES;
        SGLog(@"redesign player: cards unfolded under a video (chip %@, video %d)", SGPlayerVideoSwitch().accessibilityLabel, SGRPlayerVideoShowing());
    }
    if (objc_getAssociatedObject(cell, &kCollapsedKey)) {
        objc_setAssociatedObject(cell, &kCollapsedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        content.autoresizingMask |= UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [UIView performWithoutAnimation:^{ content.frame = cell.bounds; }];
    }
    if (!content.hidden) content.hidden = YES;
    // Nothing shows in it, and under a video it reaches up over the footer's buttons.
    if (cell.userInteractionEnabled) cell.userInteractionEnabled = NO;
}

// Spotify attaches its video only once the list has settled, which it never did with the cards folded, so
// SGRPlayerVideoShowing() alone came too late (device 9.2.6, test 13: folded 0.2 s after Switch to video, then the
// freeze). The chip reads "Switch to audio" from the start of video mode. And whatever else sets the list's layout over
// and over (more than 8 times in a second) unfolds the cards for as long as the track has its video chip.
static BOOL sg_tripped;
static NSString *sg_trippedTrack;

static NSString *playingTrack(void) {
    return SGURIString(SGPlayerState().track.URI);
}

// Not SGRPlayerVideoShowing(): Spotify keeps its video attached after Switch to audio and on to songs with no video
// (device 9.2.6, the log: "video shows" with the cover up), which left the lyrics card unfolded under the footer, taking
// its taps. A trip of the breaker holds for the rest of the track it happened on (full screen has no chip).
static BOOL keepUnfolded(void) {
    UIView *chip = SGPlayerVideoSwitch();
    // Not rangeOfString: a chip with no label (9.2.6, plain songs) answered location 0 from nil, read as found, which
    // unfolded the cards under every such song (the log: "chip (null), video 0"), over the lyrics and queue buttons.
    if ([chip.accessibilityLabel localizedCaseInsensitiveContainsString:@"audio"]) return YES;
    if (!sg_tripped) return NO;
    if ([playingTrack() isEqualToString:sg_trippedTrack]) return YES;
    sg_tripped = NO;
    return NO;
}

%hook UICollectionView
- (void)setCollectionViewLayout:(UICollectionViewLayout *)layout animated:(BOOL)animated completion:(void (^)(BOOL))completion {
    %orig;
    if (sg_tripped || ![self.accessibilityIdentifier isEqualToString:@"scrolling_npv_collection_view_accessibility_identifier"]) return;
    static CFTimeInterval first;
    static NSUInteger count;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - first > 1) {
        first = now;
        count = 0;
    }
    if (++count <= 8) return;
    sg_tripped = YES;
    sg_trippedTrack = playingTrack();
    SGLog(@"redesign player: the list's layout was set %lu times in a second, cards unfolded (chip %@)", (unsigned long)count, SGPlayerVideoSwitch().accessibilityLabel);
}
%end

%hook _TtC12Element_List18CollectionViewCell
- (UICollectionViewLayoutAttributes *)preferredLayoutAttributesFittingAttributes:(UICollectionViewLayoutAttributes *)attributes {
    UICollectionViewLayoutAttributes *result = %orig;
    UIView *cell = (UIView *)self;
    UIView *content = cell.subviews.firstObject;
    if (!content || !isPlayerCard(content)) return result;
    if (keepUnfolded()) {
        unfold(cell, content);
        return result;
    }
    collapse(cell, content, MAX(1, result.size.height));
    result.size = CGSizeMake(result.size.width, 0);

    static NSMutableSet<NSString *> *logged;
    if (!logged) logged = [NSMutableSet set];
    UIView *root = content.subviews.firstObject.subviews.firstObject;
    NSString *name = root ? NSStringFromClass(root.class) : @"nothing yet";
    if (![logged containsObject:name]) {
        [logged addObject:name];
        SGLog(@"redesign player: collapsed card root %@ (%lu kinds so far)", name, (unsigned long)logged.count);
    }
    return result;
}

// The cell's own passes may size the content to the cell again.
- (void)layoutSubviews {
    %orig;
    NSNumber *natural = objc_getAssociatedObject(self, &kCollapsedKey);
    UIView *content = ((UIView *)self).subviews.firstObject;
    // Spotify paints the card's cell grey (#2A2A2A, r 16) itself, so an unfolded card under a video showed as an empty
    // grey block below the player's controls.
    if (content.hidden && ((UIView *)self).backgroundColor && isPlayerCard(content)) ((UIView *)self).backgroundColor = nil;
    if (!natural || !content) return;
    if (keepUnfolded()) unfold((UIView *)self, content);
    else collapse((UIView *)self, content, natural.doubleValue);
}

- (void)prepareForReuse {
    %orig;
    if (!((UIView *)self).userInteractionEnabled) ((UIView *)self).userInteractionEnabled = YES;
    if (!objc_getAssociatedObject(self, &kCollapsedKey)) return;
    objc_setAssociatedObject(self, &kCollapsedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIView *content = ((UIView *)self).subviews.firstObject;
    content.autoresizingMask |= UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [UIView performWithoutAnimation:^{ content.frame = ((UIView *)self).bounds; }];
    content.hidden = NO;
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC12Element_List18CollectionViewCell"]);
}
