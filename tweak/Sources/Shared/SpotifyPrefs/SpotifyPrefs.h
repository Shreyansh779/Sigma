// Spotify's preferences object, the one Settings > Playback reads and writes.
// AdBlock/Crossfade.x hooks it.
#import <Foundation/Foundation.h>

@interface _TtC31Preferences_CorePreferencesImpl28SPTPreferencesImplementation : NSObject
- (NSInteger)audioPlayBitrate;
- (NSInteger)audioPlayBitrateNonMetered;
- (void)setAudioPlayBitrate:(NSInteger)level;
- (void)setAudioPlayBitrateNonMetered:(NSInteger)level;
- (BOOL)audioAutomix;
- (void)setAudioAutomix:(BOOL)on;
- (BOOL)audioCrossfade;
- (void)setAudioCrossfade:(BOOL)on;
- (NSInteger)audioCrossfadeTime;   // milliseconds
- (void)setAudioCrossfadeTime:(NSInteger)milliseconds;
- (NSInteger)playbackSpeed;        // percent, 100 at normal speed
@end
@compatibility_alias SPTPreferences _TtC31Preferences_CorePreferencesImpl28SPTPreferencesImplementation;
