// AutoMix: the end of a song mixed into the start of the next, on the beat, the way Apple Music's does (Mod Settings >
// Player > AutoMix), under either look. The work is on the sound this iPhone plays, so it needs neither Premium nor
// Spoof Premium, nor Spotify's own Crossfade or Automix, which should be off.
//
//     SGMixEngine.m       Spotify's sound read ahead through the change of track, and the mix played in its place
//     SGMixBuild.m        both songs' beats found and the mix made: tempo, bars, bass
//     SGMixAnalysis.m     Spotify's analysis of a song: tempo, bars, where it winds down and where it gets going
//     AutoMix.x           when to read ahead, for which songs, and Spotify's seeks and skips
//     AutoMixLabel.x      "Mixing" under the player's bar
//     AutoMixSettings.m   the page
//
// Reading ahead past a song's end, not skipping, is what gets the next song's start: Spotify goes from one to the next
// itself, and with anything missing the sound held simply plays on. Spotify names the next song when it likes, seen on
// 9.2.6 both 1.3 s after its first frame was read and 18 s after, once the last song's own length was up. So nothing
// waits for the name: the stream says where each song starts, and the clock shown is taken from it (SGAutoMixLeadOf).
//
// Nothing is mixed with Karaoke on, at another speed than 1x, on repeat one, with a sleep timer ending at the song or
// the album, between songs of an album played in order, or into anything but a song.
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
// Whether two songs sound together now; the notification is posted as that changes. Main thread.
BOOL SGAutoMixMixing(void);
extern NSString *const SGAutoMixMixingNotification;

// For SGSingLeadOf, from any thread: whether it was switched on this launch, the seconds Spotify's
// clock is ahead of what is heard, less than 0 where it is behind, and when the last seek or skip dropped them.
BOOL SGAutoMixRuns(void);
// For a state of `track` at `position` at that time; `runs` while it is not paused.
double SGAutoMixLeadOf(NSString *track, double position, CFAbsoluteTime at, BOOL runs);
CFAbsoluteTime SGAutoMixFlushedAt(void);
