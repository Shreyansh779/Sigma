// Switch to video hidden from the player, under either look (SGKeyHideVideoSwitch, off until switched on).
//
// The switch is the chip Spotify puts over the track's title for a song with a music video, Switch to
// video and, once switched, Switch to audio. Its accessibility identifier is nowplaying-npv-musicvideos-switch:
// in 9.1.78's strings it sits between NowPlaying_ElementsKit's AudioVideoSwitchButtonAdapter and the
// sNowPlayingMusicVideosSwitchToVideo and ...SwitchToAudio strings, and no recorded tree shows it yet. The
// chips are FloatingElementsUnit's (Redesigned/Player/PlayerLyrics.x), a unit of Spotify's player that both
// looks keep, so its pass looks for it there. It goes by alpha, not hidden, since it may sit in one of
// Spotify's stacks (AGENTS.md); at alpha 0 it takes no touches and says nothing to VoiceOver.
#import "Core/SGCore.h"
#import "PlayerSettings.h"

static NSString *const kSwitchIdentifier = @"nowplaying-npv-musicvideos-switch";

static __weak UIView *sg_switch;

UIView *SGPlayerVideoSwitch(void) {
    UIView *videoSwitch = sg_switch;
    return videoSwitch.window && !CGRectIsEmpty(videoSwitch.frame) ? videoSwitch : nil;
}

void SGPlayerActivateVideoSwitch(UIView *videoSwitch) {
    if ([videoSwitch isKindOfClass:UIControl.class]) [(UIControl *)videoSwitch sendActionsForControlEvents:UIControlEventTouchUpInside];
    else [videoSwitch accessibilityActivate];
}

// Every switch in the player: on 9.2.6 the unit holds a 0x0 one while the one on screen sits elsewhere in it.
static void switchesIn(UIView *root, int depth, NSMutableArray<UIView *> *found) {
    if ([root.accessibilityIdentifier isEqualToString:kSwitchIdentifier]) [found addObject:root];
    if (depth > 30) return;
    for (UIView *child in root.subviews) switchesIn(child, depth + 1, found);
}

%hook _TtC20NowPlaying_ModesImpl20FloatingElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    UIViewController *player = (UIViewController *)self;
    while (player.parentViewController) player = player.parentViewController;
    NSMutableArray<UIView *> *found = [NSMutableArray array];
    switchesIn(player.viewIfLoaded, 0, found);
    static NSHashTable *logged;
    if (!logged) logged = [NSHashTable weakObjectsHashTable];
    for (UIView *videoSwitch in found) {
        if (![logged containsObject:videoSwitch] && !CGRectIsEmpty(videoSwitch.frame)) {
            [logged addObject:videoSwitch];
            SGLog(@"player: Switch to video hidden, %@ %@ in %@ (%lu in the player)", NSStringFromClass(videoSwitch.class),
                  NSStringFromCGRect(videoSwitch.frame), NSStringFromClass(videoSwitch.superview.class), (unsigned long)found.count);
        }
        // Alpha alone: at 0 the chip takes no touches and VoiceOver skips it, and Spotify reuses this chip for Switch to
        // audio, bringing its alpha back but nothing else, so anything more left that chip dead.
        videoSwitch.alpha = 0;
        if (!CGRectIsEmpty(videoSwitch.frame)) sg_switch = videoSwitch;
    }
}
%end

// Spotify brings the chip's alpha back on its own (Switch to audio, a new track), between the unit's passes.
%hook _TtCCO22NowPlaying_ElementsKit10NowPlaying6Button7Primary
- (void)setAlpha:(CGFloat)alpha {
    %orig([((UIView *)self).accessibilityIdentifier isEqualToString:kSwitchIdentifier] ? 0 : alpha);
}
%end

%ctor {
    // The redesign always hides it: its ⋯ menu offers it instead (Redesigned/Player/PlayerMenu.m).
    if (!SGHidden(SGKeyHideVideoSwitch) && !SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC20NowPlaying_ModesImpl20FloatingElementsUnit", @"_TtCCO22NowPlaying_ElementsKit10NowPlaying6Button7Primary"]);
}
