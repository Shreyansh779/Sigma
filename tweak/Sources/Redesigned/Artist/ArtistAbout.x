// Artist redesign: the About card's caption on glass, a switch in Albums & artists (SGRKeyArtistAboutGlass, on
// until switched off). Adapted from Vitrine's Redesigned/Artist/ArtistAbout.x, which runs it only below iOS 26;
// here it runs on 26, the redesign's one OS, and is untested on a phone.
//
// Tree (Vitrine's, 9.1.90): Creator_ECMKit.CreatorBiographyCardLayout 382x452.5, r=16, clips, bg #282828, holding
// the picture and, at its foot, a plain UIView 382x166 bg #282828 with the rank, the name, Follow, the listeners
// and the biography. Both grays go; the caption gets a pane of glass, dimmed, the card keeps its corners.
// Threading: main thread only.
#import "Core/SGCore.h"
#import "Core/SGGlass.h"
#import "Artist.h"

static BOOL sg_on;
static char kCardKey, kPaneKey, kDimKey;

// Spotify's card gray: an opaque neutral between #202020 and #303030.
static BOOL isCardGray(CGColorRef color) {
    if (!color || CGColorGetAlpha(color) < 0.95 || CGColorGetNumberOfComponents(color) < 3) return NO;
    const CGFloat *c = CGColorGetComponents(color);
    return c[0] > 0.12 && c[0] < 0.19 && fabs(c[0] - c[1]) < 0.01 && fabs(c[1] - c[2]) < 0.01;
}

static void dressCard(UIView *card) {
    if (!card.window || card.bounds.size.width < 1) return;
    UIView *info = nil;
    for (UIView *sub in card.subviews) {
        if (![sub isMemberOfClass:UIView.class]) continue;
        if (sub.bounds.size.width < card.bounds.size.width - 2 || sub.bounds.size.height < 75) continue;
        if (sub.frame.origin.y < card.bounds.size.height * 0.45) continue;
        // Gray on the first pass, clear once dressed: a dressed caption is known by its pane.
        if (!isCardGray(sub.layer.backgroundColor) && !objc_getAssociatedObject(sub, &kPaneKey)) continue;
        info = sub;
        break;
    }
    if (!info) return;
    if (isCardGray(card.layer.backgroundColor)) card.backgroundColor = UIColor.clearColor;
    info.backgroundColor = UIColor.clearColor;
    UIVisualEffectView *pane = SGGlassFor(info, &kPaneKey);
    pane.frame = info.bounds;
    pane.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    pane.userInteractionEnabled = NO;
    pane.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    SGShapeGlass(pane, 22, NO);
    // A black film over the glass so the biography's white text keeps its contrast on a bright photo.
    UIView *dim = objc_getAssociatedObject(info, &kDimKey);
    if (!dim) {
        dim = [UIView new];
        dim.userInteractionEnabled = NO;
        dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
        dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        dim.layer.cornerRadius = 22;
        dim.layer.cornerCurve = kCACornerCurveContinuous;
        objc_setAssociatedObject(info, &kDimKey, dim, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    dim.frame = info.bounds;
    if (dim.superview != info) [info insertSubview:dim aboveSubview:pane];
}

void SGRArtistDressAbout(UIView *cell) {
    // The card is 452pt tall; a shorter cell is never it, and is not walked on every pass of the scroll.
    if (!sg_on || cell.bounds.size.height < 300) return;
    UIView *card = objc_getAssociatedObject(cell, &kCardKey);
    if (!card || ![card isDescendantOfView:cell]) {
        __block UIView *found = nil;
        SGForEachView(cell, ^(UIView *v) {
            if (!found && [NSStringFromClass(v.class) hasSuffix:@"CreatorBiographyCardLayout"]) found = v;
        });
        card = found;
        objc_setAssociatedObject(cell, &kCardKey, card, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (card) dressCard(card);
}

%ctor {
    if (!SGRedesignedUI()) return;
    sg_on = SGEnabled(SGRKeyArtistAboutGlass);
}
