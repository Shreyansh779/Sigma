// Settings of the player that hold for either look.
#import <UIKit/UIKit.h>

UIViewController *SGLockScreenWidgetPage(void);

// Switch to video hidden from the player under either look (VideoSwitch.x), off until switched on.
#define SGKeyHideVideoSwitch @"spotifyglass.hide.videoSwitch"
// The chip on screen while it is hidden, nil when the song has none (VideoSwitch.x): the redesign always hides it and
// offers it in the player's ⋯ menu instead. Its label is Spotify's ("Switch to video", "Switch to audio").
UIView *SGPlayerVideoSwitch(void);
// Does what a tap on the chip does.
void SGPlayerActivateVideoSwitch(UIView *videoSwitch);

// A tap on the cover opens Spotify's full screen cover unless this is on, under either look: each look's handleTap hook
// on CoverArtTiltView returns before Spotify's (Native/Player/Player.x, Redesigned/Player/PlayerArtwork.x). Off until
// switched on.
#define SGKeyHideFullScreenCover @"spotifyglass.hide.fullScreenCover"
