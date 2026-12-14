// Keeps the areas the redesign stripped transparent when Spotify repaints them, and learns which views
// could be the now playing bar's card from the album-color paint.
#import "Core/SGCore.h"
#import "SGRRepaint.h"

__weak UIView *sgr_nowPlayingRoot = nil;
NSHashTable<UIView *> *sgr_nowPlayingPainted = nil;
__weak UIView *sgr_lyricsPageRoot = nil;
__weak UIView *sgr_playlistRoot = nil;
__weak UIView *sgr_albumRoot = nil;
__weak UIView *sgr_artistRoot = nil;

%hook CALayer
- (void)setBackgroundColor:(CGColorRef)color {
    if (!color) {
        %orig;
        return;
    }
    UIView *barRoot = sgr_nowPlayingRoot, *lyricsRoot = sgr_lyricsPageRoot;
    UIView *playlistRoot = sgr_playlistRoot, *albumRoot = sgr_albumRoot, *artistRoot = sgr_artistRoot;
    if (barRoot || lyricsRoot || playlistRoot || albumRoot || artistRoot) {
        UIView *view = (UIView *)self.delegate;
        if ([view isKindOfClass:UIView.class] && view.layer == self && !SGKeepsColor(view)) {
            // One walk answers SGIsInside for all five roots: each stops at the same first effect view. This runs
            // for every layer the app paints, so five walks up to the window were five times the cost.
            BOOL bar = NO, lyrics = NO, page = NO;
            for (UIView *v = view; v; v = v.superview) {
                if ([v isKindOfClass:UIVisualEffectView.class]) break;
                bar = bar || v == barRoot;
                lyrics = lyrics || v == lyricsRoot;
                page = page || v == playlistRoot || v == albumRoot || v == artistRoot;
            }
            if (bar) {
                // Its size is judged when the bar picks its card: Spotify can paint a card before it sizes it.
                if (SGIsVisibleColor(color) && ![sgr_nowPlayingPainted containsObject:view]) {
                    [sgr_nowPlayingPainted addObject:view];
                    dispatch_async(dispatch_get_main_queue(), ^{ [barRoot.superview setNeedsLayout]; });
                }
                color = NULL;
            } else if (lyrics) {
                color = NULL;
            } else if (page && SGIsBaseSurface(color)) {
                color = NULL;
            }
        }
    }
    %orig(color);
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
}
