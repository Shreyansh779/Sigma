// Player redesign: the player never scrolls up. Scrolling stays on because Spotify's dismiss pull rides on
// the list's own pan and starts only at its top, so the offset is clamped instead; the insets stay
// Spotify's, since changing one mid-drag moves the offset under the finger.
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"

static NSString *const kListIdentifier = @"scrolling_npv_collection_view_accessibility_identifier";

static __weak UIScrollView *sg_loggedList;
static char kListKey;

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

// With a music video on, Spotify cuts the player's page (the list's first supplementary view, holding SPTNowPlayingView)
// to 624 of 874 for cards to peek below it (device 9.2.6, 2026-12-14). The redesign keeps the cards folded, so the
// page goes back to the list's full height: the controls then sit where they do over a cover, and below 624 they
// can be touched, which outside the cut page they cannot.
static char kPageKey, kObservedKey;

static void fillPage(UIView *list) {
    Class page = NSClassFromString(@"_TtC12Element_List21SupplementaryItemView");
    CGFloat height = list.bounds.size.height;
    for (UIView *view in list.subviews) {
        if (![view isKindOfClass:page] || CGRectGetMinY(view.frame) > 0.5 || view.frame.size.height >= height - 0.5) continue;
        if (!SGRFindByIdentifier(view, @"SPTNowPlayingView", &kPageKey)) continue;
        CGRect frame = view.frame;
        static NSUInteger logged;
        if (logged++ < 3) SGLog(@"redesign player: the page taken from %.0f to the list's %.0f", frame.size.height, height);
        frame.size.height = height;
        view.frame = frame;
    }
}

%hook _TtC21NowPlaying_ScrollImpl23NPVScrollViewController
- (void)scrollViewDidScroll:(UIScrollView *)list {
    holdAtTop(list);
    %orig;
}
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *list = SGRFindByIdentifier(((UIViewController *)self).viewIfLoaded, kListIdentifier, &kListKey);
    if (!list) return;
    // The list lays its page out again on its own passes, which the controller does not see.
    if (!objc_getAssociatedObject(list, &kObservedKey)) {
        objc_setAssociatedObject(list, &kObservedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        SGRObserveLayout(list, ^(UIView *laidOut) { fillPage(laidOut); });
    }
    fillPage(list);
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC21NowPlaying_ScrollImpl23NPVScrollViewController"]);
}
