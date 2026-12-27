// AutoMix: the end of a song mixed into the start of the next, on the beat, the way Apple Music's does (Mod Settings >
// Player > AutoMix), under either look. The work is on the sound this iPhone plays, so it needs neither Premium nor
// Spoof Premium.
//
//     SGMixDriver.m       when to mix: reads the song's end ahead, asks for the next song, has the mix made
//     SGMixEngine.m       Spotify's sound read ahead of what plays, and the mix played in its place
//     SGMixBuild.m        both songs' beats found and the mix made: tempo, bars, bass
//     SGMixAnalysis.m     Spotify's analysis of a song: tempo, bars, where it winds down and where it gets going
//     AutoMix.x           Spotify's side: what plays, its skip, the render, and the listener's seeks and skips
//     AutoMixLabel.x      "Mixing" under the player's bar
//     AutoMixSettings.m   the page
//
// The first four know nothing of Apple's or Spotify's code, and harness/automix runs them against a stand-in for Spotify.
//
// The end of the song is read and held, then Spotify is asked to go to its next song, some 3 s before the mix. So the
// title, the cover and the clock change as they do on a tap of Next, and what is heard is what was held. Reading on
// past the end instead, with no skip, left Spotify naming the next song only when the last one's length was up, up to
// 18 s after it was heard (9.2.6). The clock shown is taken from the sound (SGAutoMixLeadOf). Where Spotify limits skips
// (Free without Spoof Premium), each mix uses one, and there is none once they are used up.
//
// Nothing is mixed with Karaoke on, at another speed than 1x, with Spotify's own Crossfade on, on repeat one, with a
// sleep timer ending at the song or the album, between songs of an album played in order, or into anything but a song.
//
// After Retrine's AutoMix (GPL-3.0, https://github.com/oneulddu/Retrine), whose use of Spotify's analysis it follows; its engine, beat
// matching and clock are Sigma's own.
#import <UIKit/UIKit.h>

#define SGKeyAutoMix @"spotifyglass.automix"                  // off until switched on; read live
#define SGKeyAutoMixSeconds @"spotifyglass.automix.seconds"   // how long a mix is, 8 until set
double SGAutoMixSeconds(void);
UIViewController *SGAutoMixSettingsPage(void);
// What the last mix was, or why there was none, in a sentence; nil before the first. Main thread.
NSString *SGAutoMixLast(void);
// From the next song's title to the end of the mix; the notification is posted as that changes. Main thread.
BOOL SGAutoMixMixing(void);
extern NSString *const SGAutoMixMixingNotification;

// For SGSingLeadOf, from any thread: whether it was switched on this launch, the seconds Spotify's
// clock is ahead of what is heard, less than 0 where it is behind, and when the last seek or skip dropped them.
BOOL SGAutoMixRuns(void);
// For a state of `track` at `position` at that time; `runs` while it is not paused.
double SGAutoMixLeadOf(NSString *track, double position, CFAbsoluteTime at, BOOL runs);
CFAbsoluteTime SGAutoMixFlushedAt(void);
