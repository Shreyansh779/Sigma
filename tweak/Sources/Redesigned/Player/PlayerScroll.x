// Player redesign: the player never scrolls up. Scrolling stays on because Spotify's dismiss pull rides on
// the list's own pan and starts only at its top, so the offset is clamped instead; the insets stay
// Spotify's, since changing one mid-drag moves the offset under the finger.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"

static NSString *const kListIdentifier = @"scrolling_npv_collection_view_accessibility_identifier";

static __weak UIScrollView *sg_loggedList;

static void holdAtTop(UIScrollView *list) {
    if (![list.accessibilityIdentifier isEqualToString:kListIdentifier]) return;
    CGFloat top = -list.adjustedContentInset.top;
    CGPoint offset = list.contentOffset;
    if (offset.y <= top) return;
    CGFloat past = offset.y - top;
    list.contentOffset = CGPointMake(offset.x, top);

    if (sg_loggedList == list) return;
    sg_loggedList = list;
    SGLog(@"redesign player: scroll held at the top, %.0fpt up taken back (%@)", past, list.isDragging ? @"drag" : @"no finger");
}

%hook _TtC21NowPlaying_ScrollImpl23NPVScrollViewController
- (void)scrollViewDidScroll:(UIScrollView *)list {
    holdAtTop(list);
    %orig;
}
%end

// Spotify's strip along the player's bottom (8, 823, 386x51 on a 402x874 phone, device 9.2.6) that a tap scrolls down
// to the cards. The redesign has no cards to scroll to, and the strip took every tap on the lower half of the lyrics
// and queue glyphs, the row having moved down over it (PlayerFooter.x): they worked one tap in several.
%hook _TtC21NowPlaying_ScrollImpl28NPVTapToScrollViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    UIView *strip = ((UIViewController *)self).viewIfLoaded;
    if (!strip.userInteractionEnabled) return;
    strip.userInteractionEnabled = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ SGLog(@"redesign player: Spotify's tap to scroll strip at %@ takes no touches", NSStringFromCGRect(strip.frame)); });
}
- (void)didTapToScroll {
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC21NowPlaying_ScrollImpl23NPVScrollViewController", @"_TtC21NowPlaying_ScrollImpl28NPVTapToScrollViewController"]);
}
