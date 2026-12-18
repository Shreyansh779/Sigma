// The cover art as a background: shrunk until no shape of it survives, blurred, under a scrim
// darkening towards the bottom. Native/Player/Player.x puts one behind the player, Native/Playlist/Playlist.x
// and Native/Album/Album.x behind the playlist and album headers.
#import <UIKit/UIKit.h>

UIImage *SGBackdropSample(UIImage *cover);
// The scrim runs from 0.40 black at the top to `bottomAlpha` at the bottom.
UIView *SGBackdropMake(CGRect frame, CGFloat bottomAlpha);
UIImageView *SGBackdropImageView(UIView *backdrop);
// Puts one backdrop (scrim to 1) into `header` at index 1, kept on the header, resampled only when `image` changes.
void SGBackdropInstall(UIView *header, UIImage *image);
