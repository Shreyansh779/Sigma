#import <UIKit/UIKit.h>
#import "SGUIMode.h"
#import "SGLog.h"
#import "SGPrefs.h"

BOOL SGRedesignTested(void) {
    if (@available(iOS 26.0, *)) return YES;
    return NO;
}

static NSString *const kStarting = @"spotifyglass.redesign.untested.starting";
static const NSTimeInterval kStarted = 15;

// Below iOS 26 a launch with the redesign leaves a mark that comes off once the main queue has run 15 s,
// or as Spotify first leaves the front. A launch that hung reaches neither, so the next one finds the mark
// and starts native. A background launch (a push, the Live Activity) is not a hang: iOS may suspend and end
// it inside 15 s, so the mark goes as soon as the launch turns out to be in the background.
// shortcut: a force quit in the first 15 s counts as a hang and a hang later on is not caught; fine while
// below-26 is a warned, untested path.
static BOOL startsUntested(void) {
    NSUserDefaults *store = NSUserDefaults.standardUserDefaults;
    id reached = [store objectForKey:kStarting];
    if (reached) {
        [store removeObjectForKey:kStarting];
        SGSetEnabled(SGKeyRedesign, NO);
        SGSetEnabled(SGKeyRedesignUntested, NO);
        SGLog(@"ui: the last launch with the redesign on iOS %@ got only as far as %@, so this one is native",
              NSProcessInfo.processInfo.operatingSystemVersionString, [reached isKindOfClass:NSString.class] ? reached : @"loaded");
        return NO;
    }
    [store setObject:@"loaded" forKey:kStarting];
    [store synchronize];   // on disk before a watchdog kill, which skips the usual write-back
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kStarted * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [store removeObjectForKey:kStarting];
    });
    NSMutableArray *tokens = [NSMutableArray array];
    void (^started)(NSNotification *) = ^(NSNotification *note) {
        if ([note.name isEqualToString:UIApplicationDidFinishLaunchingNotification]
            && UIApplication.sharedApplication.applicationState != UIApplicationStateBackground) {
            if ([store objectForKey:kStarting]) [store setObject:@"launched" forKey:kStarting];
            return;
        }
        if ([note.name isEqualToString:UIApplicationDidBecomeActiveNotification]) {
            if ([store objectForKey:kStarting]) [store setObject:@"active" forKey:kStarting];
            return;
        }
        for (id token in tokens) [NSNotificationCenter.defaultCenter removeObserver:token];
        [tokens removeAllObjects];
        [store removeObjectForKey:kStarting];
    };
    for (NSNotificationName name in @[UIApplicationDidFinishLaunchingNotification, UIApplicationDidBecomeActiveNotification,
                                      UIApplicationWillResignActiveNotification, UIApplicationDidEnterBackgroundNotification]) {
        [tokens addObject:[NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:started]];
    }
    return YES;
}

BOOL SGRedesignedUI(void) {
    static BOOL on;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        on = SGRedesignedUIStored() && (SGRedesignTested() || startsUntested());
        // A switch left on from before the warning existed, so the row does not show a look that is not running.
        if (!on && SGFlag(SGKeyRedesign, NO)) SGSetEnabled(SGKeyRedesign, NO);
        SGLog(@"ui: %@%@", on ? @"redesigned" : @"native", SGRedesignTested() ? @"" : @" (untested below iOS 26)");
    });
    return on;
}

BOOL SGNativeUI(void) {
    return !SGRedesignedUI();
}

BOOL SGRedesignedUIStored(void) {
    return SGFlag(SGKeyRedesign, NO) && (SGRedesignTested() || SGFlag(SGKeyRedesignUntested, NO));
}
