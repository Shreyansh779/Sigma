// The base of every page of the mod's, pushable onto Spotify's own navigation stack.
#import <UIKit/UIKit.h>

@interface SGPage : UITableViewController
@end

// A repeating timer for what a page shows. It rests while Spotify is in the background, which viewDidDisappear does not
// tell of, and ticks at once as Spotify comes back. It ends when it is let go.
@interface SGPageTimer : NSObject
+ (instancetype)every:(NSTimeInterval)seconds inMode:(NSRunLoopMode)mode do:(void (^)(void))tick;
@end

// Registers SGPage as one of Spotify's pages; called once, from the settings hook's %ctor.
void SGRegisterPages(void);
// Pushes the page if it can go on Spotify's stack, presents it otherwise.
void SGShowPage(UIViewController *owner, UIViewController *page);
// Mod Settings, pushed onto the selected tab's stack; `source` is any view on the tab bar.
void SGOpenModSettings(UIView *source);
