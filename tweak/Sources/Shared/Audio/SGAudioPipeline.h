#pragma once
#import <AudioToolbox/AudioToolbox.h>
#import <Foundation/Foundation.h>
#include <stdbool.h>

typedef enum {
    SGAudioStageSing,
    SGAudioStageSpeedPitch,
    SGAudioStageEffects,
    SGAudioStageHaptics,
    SGAudioStageCount
} SGAudioStage;

typedef struct {
    // Non-render thread: start or format change, before output is started.
    void (*prepare)(AudioUnit output);
    // Render thread: output-domain processors run once, in the order above.
    AURenderCallback output;
} SGAudioProcessor;

// Register immutable, process-lifetime storage, during startup only. No dynamic callbacks/blocks.
bool SGAudioPipelineRegister(SGAudioStage stage, const SGAudioProcessor *processor);
// Startup only: the rate Spotify's mixer and its output's input are set to, in place of the one Spotify asks
// (0 leaves Spotify's). RemoteIO converts to the hardware itself.
void SGAudioPipelineRequestRate(Float64 rate);
bool SGAudioPipelineAvailable(void);
bool SGAudioPipelineTapped(void);
UInt32 SGAudioPipelineMaximumFrames(void);
// While on, Spotify starting an output that already plays leaves it playing as it is: setting it up again costs a buffer
// of sound. For sound held through a skip (Shared/AutoMix). Any thread.
void SGAudioPipelineHoldSteady(bool on);
// Input to speed/pitch: the mixer in unique sample-time chunks, then source-domain processing.
OSStatus SGAudioPipelinePull(UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time);
typedef OSStatus (*SGAudioSourceProcessor)(void *context, UInt32 frames, AudioBufferList *data,
                                          const AudioTimeStamp *time);
OSStatus SGAudioPipelinePullOriginal(UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time);
// When `sounding` is non-NULL, stops at the first source chunk marked silent and reports its prefix.
OSStatus SGAudioPipelinePullOriginalAvailable(UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time,
                                             UInt32 *sounding);
bool SGAudioPipelineSetSourceProcessor(SGAudioSourceProcessor processor, void *context);
bool SGAudioPipelineSourceFormat(AudioStreamBasicDescription *format); // off-render snapshot
// A pull processor either handles the buffer (including an error) or leaves source unconsumed.
typedef bool (*SGAudioPullProcessor)(UInt32 frames, AudioBufferList *data, OSStatus *status);
void SGAudioPipelineSetPullProcessor(SGAudioPullProcessor processor);
