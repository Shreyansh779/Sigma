// "Mixing" under the player's bar, between the two times, from the next song's title to the end of the mix: where Apple
// Music says it.
// Both looks' players keep their times in one of these two units, so the label is drawn once, in the times' own font and
// colour, and rides with the unit wherever the player moves it.
//
// Threading: main thread only.
#import "Core/SGCore.h"
#import "AutoMix.h"

static char kLabelKey;
static NSHashTable<UIView *> *sg_hosts;   // the units' views, held weakly

static void show(UILabel *label, BOOL shown) {
    if ((label.alpha > 0) == shown) return;
    [UIView animateWithDuration:0.4 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ label.alpha = shown; } completion:nil];
}

// Added again on every pass and every showing: iOS drops a layer's animations when the app leaves the screen.
static void breathe(UILabel *label) {
    if (UIAccessibilityIsReduceMotionEnabled() || [label.layer animationForKey:@"breathe"]) return;
    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    pulse.fromValue = @1;
    pulse.toValue = @1.06;
    pulse.duration = 0.9;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [label.layer addAnimation:pulse forKey:@"breathe"];
}

static void place(UIView *host) {
    BOOL mixing = SGAutoMixMixing();
    UILabel *label = objc_getAssociatedObject(host, &kLabelKey);
    if (!mixing) {
        if (!label) return;
        show(label, NO);
        [label.layer removeAnimationForKey:@"breathe"];
        return;
    }
    UILabel *time = (UILabel *)SGFirstView(host, ^BOOL(UIView *view) {
        return [view isKindOfClass:UILabel.class] && [view.accessibilityIdentifier isEqualToString:@"now-playing-time-take-label-internal"];
    });
    if (!time) { SGLogOnce(@"automix: the player's times not found, no Mixing label"); return; }
    if (!label) {
        label = [UILabel new];
        label.text = @"Mixing";
        label.alpha = 0;
        objc_setAssociatedObject(host, &kLabelKey, label, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [host addSubview:label];
    }
    label.font = [UIFont systemFontOfSize:time.font.pointSize weight:UIFontWeightSemibold];
    label.textColor = time.textColor;
    CGSize size = [label sizeThatFits:host.bounds.size];
    // Bounds and center, not the frame: the pulse is a transform.
    label.bounds = (CGRect){CGPointZero, size};
    label.center = CGPointMake(CGRectGetMidX(host.bounds), CGRectGetMidY([host convertRect:time.bounds fromView:time]));
    show(label, YES);
    breathe(label);
}

static void laidOut(UIViewController *unit) {
    UIView *host = unit.viewIfLoaded;
    if (!host) return;
    [sg_hosts addObject:host];
    place(host);
}

%hook _TtC20NowPlaying_ModesImpl19DurationElementUnit
- (void)viewDidLayoutSubviews {
    %orig;
    laidOut((UIViewController *)self);
}
%end

%hook _TtC32ReinventFree_ReinventFreeNpvImpl20DurationElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    laidOut((UIViewController *)self);
}
%end

%ctor {
    sg_hosts = [NSHashTable weakObjectsHashTable];
    %init;
    [NSNotificationCenter.defaultCenter addObserverForName:SGAutoMixMixingNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        for (UIView *host in sg_hosts.allObjects) place(host);
    }];
}
