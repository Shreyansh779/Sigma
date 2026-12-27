// The lock screen's artwork for a song with no moving artwork of its own (LockScreenMotion.x): its cover the
// full width of the 3:4 picture, sharp, its top and bottom edges fading into their own colours darkened.
// Core Graphics only, on the CPU, since the lock screen asks while Spotify is in the background.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

// NULL for a NULL cover. `size` is SGLyricsClipSize's.
CGImageRef SGCoverClipFrame(CGImageRef cover, CGSize size) CF_RETURNS_RETAINED;
