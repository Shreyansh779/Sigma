// The artwork field: one continuous colour taken from the artwork's main colour (SGRPalette.h) behind
// a whole redesigned page, with no card and no seam anywhere. The player's field is the artwork itself
// instead, blurred and turning (flows, fluid).
//
// Still, nothing is blurred live and nothing is masked: the view draws a solid colour layer and a black
// gradient layer (the redesign is AMOLED throughout, fading the colour to black down the page), so it
// costs a few composited layers while the page moves. A new colour crossfades over SGRCrossfade; the
// same image again is a no-op.
//
// Ownership: the screen that installs a field owns it (usually retained by its superview and an
// associated object). The field retains its last image and palette only.
// Threading: main thread only; the palette work it starts runs off it.
#import <UIKit/UIKit.h>

// Posted on the main thread by a field whose colour changed, with the field as the object and the
// new colour under "color".
extern NSNotificationName const SGRFieldColorDidChangeNotification;

@interface SGRArtworkField : UIView
// Where the colour, the fade to black and the moving field reach past the bounds (overscroll, a plane
// that does not clip): positive values draw outside. The field never clips.
@property (nonatomic) UIEdgeInsets bleed;
// The player's field also carries the artwork itself at the top, blurred and dimmed and dissolving into the
// colour (Still, in the player's Background choice).
@property (nonatomic) BOOL showsBackdrop;
// The backdrop's height in points from the top of the bounds; 0 is the window's height.
@property (nonatomic) CGFloat backdropHeight;
// The player's moving field instead of the still backdrop (SGRFlow.h): the artwork's colours drifting over the
// whole of the bounds, with no fade to black. It moves only while the field is in a window, the app is in
// front, the player is not opening or closing, Reduce Motion and Low Power Mode are off and nothing holds it
// (motionHeld); otherwise it stays still where it was.
@property (nonatomic) BOOL flows;
// Fluid artwork instead (SGRFluid.h): the cover itself blurred and slowly turning over the whole of the
// bounds, under the same conditions for moving as `flows`. Setting one turns the other off.
@property (nonatomic) BOOL fluid;
// Held still by the owner (the player while playback is paused).
@property (nonatomic) BOOL motionHeld;
// Covered by something opaque the owner lays over the whole of the bounds (the player's Animated artwork
// clip): the Fluid copies are hidden rather than composited under it for nothing, and come back where they
// were when it is NO again.
@property (nonatomic) BOOL covered;
// SGRNeutralField until a colour arrives.
@property (nonatomic, readonly) UIColor *fieldColor;

// A colour Spotify already has for the page (the player's background colour), made fit to be a field
// and shown until the first artwork has been read; ignored after that.
- (void)setProvisionalColor:(UIColor *)color;
// Reads the artwork off the main thread and crossfades the result in (without animation when
// `animated` is NO or the field is not in a window). The same image, or the same non-nil identity,
// as the last call is a no-op, and a result that lands after a newer call is dropped. nil keeps
// what the field shows.
- (void)setArtwork:(UIImage *)image identity:(NSString *)identity animated:(BOOL)animated;
// `colored` once, as soon as the field shows a colour of the page's own -- read from the artwork, or the
// page's preferred one -- rather than the neutral it starts with; at once if it already does. For a page
// that waits to be shown until it has its colour (SGRReveal.h).
- (void)whenColored:(void (^)(void))colored;
@end

// A page's field, kept on the page under the page's own associated-object key (one per page kind).
// The field on `view` or its nearest ancestor, or nil.
SGRArtworkField *SGRFieldOn(UIView *view, const void *key);
// That field's colour, or SGRNeutralField without one.
UIColor *SGRFieldColorOn(UIView *view, const void *key);
// Hands `image` (nil is ignored) to that field.
void SGRFieldSetArtwork(UIView *view, const void *key, UIImage *image);
// The page's field, made the first time with `bleed`, marking the page's colour revealed (SGRReveal.h)
// once it is coloured; `label` names the page in the log.
SGRArtworkField *SGRFieldIn(UIView *page, const void *key, UIEdgeInsets bleed, NSString *label);
