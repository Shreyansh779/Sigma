// AutoMix's page, on Mod Settings > Player.
#import "AutoMix.h"
#import "Core/SGCore.h"
#import "Settings/SGModPage.h"

double SGAutoMixSeconds(void) {
    double seconds = [NSUserDefaults.standardUserDefaults doubleForKey:SGKeyAutoMixSeconds];
    return seconds >= 4 && seconds <= 12 ? seconds : 8;
}

UIViewController *SGAutoMixSettingsPage(void) {
    return [[SGModPage alloc] initWithTitle:@"AutoMix" intro:nil sections:@[
        SGNotedSection(nil, @[SGOptionRow(@"AutoMix", @"Mixes each song into the next, on the beat", SGKeyAutoMix)],
            @"Songs up to 15% apart in tempo are matched: both glide from the one's tempo to the other's with their pitch kept, "
            @"their bars line up and the bass changes hands halfway. Others get a shorter, plain blend. Works without Premium. "
            @"Applies from the next change of song."),
        SGSection(nil, @[SGSliderRow(@"Mix length", nil, 4, 12, 1, ^double { return SGAutoMixSeconds(); }, ^(double value) {
            [NSUserDefaults.standardUserDefaults setDouble:value forKey:SGKeyAutoMixSeconds];
        }, ^NSString *(double value) { return [NSString stringWithFormat:@"%.0f s", value]; })]),
        SGNotedSection(nil, @[SGStatRow(@"Last mix", ^NSString *{ return SGAutoMixLast() ?: @"None yet"; })],
            @"The next song's title comes up about 3 seconds before the mix, sooner with the screen off. Nothing is mixed with "
            @"Spotify's own Crossfade or Karaoke on, at a speed other than 1x, on repeat one, with a sleep timer ending at the "
            @"song or album, on another device, or between songs of an album played in order. On Free without Spoof Premium "
            @"each mix uses one of your skips."),
    ] footer:nil];
}
