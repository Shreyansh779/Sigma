#pragma once
// Reading the music output's buffers, shared by Audio effects and Music Haptics: the output unit's format, its
// layout packed into one word for the render thread, and the samples. The render-thread helpers are static
// inline C; SGAudioReadOutputFormat and SGAudioFormatText run off the render thread only.
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>

// A sample as float, from 16-bit integer, 32-bit integer (fixed point when `fraction` is set) or 32-bit float.
static inline float SGAudioReadSample(const void *data, UInt32 index, UInt32 bytes, BOOL isFloat, UInt32 fraction) {
    if (bytes == 4) {
        if (isFloat) return ((const float *)data)[index];
        int32_t value = ((const int32_t *)data)[index];
        return fraction ? (float)((double)value / (double)(1u << fraction)) : (float)(value / 2147483648.0);
    }
    return ((const int16_t *)data)[index] / 32768.0f;
}

// The format's flags in the low 32 bits, then channels, then bytes per sample, so the render thread never reads
// half of a change.
static inline uint64_t SGAudioLayoutPack(AudioStreamBasicDescription format) {
    return (uint64_t)format.mFormatFlags | (uint64_t)(format.mChannelsPerFrame & 0xffff) << 32 | (uint64_t)(format.mBitsPerChannel / 8) << 48;
}

typedef struct {
    UInt32 channels, bytes, fraction;
    BOOL isFloat, split;
} SGAudioLayout;

static inline SGAudioLayout SGAudioLayoutUnpack(uint64_t layout) {
    UInt32 formatFlags = (UInt32)layout;
    return (SGAudioLayout){
        .channels = (UInt32)(layout >> 32) & 0xffff,
        .bytes = (UInt32)(layout >> 48),
        .fraction = (formatFlags & kLinearPCMFormatFlagsSampleFractionMask) >> kLinearPCMFormatFlagsSampleFractionShift,
        .isFloat = (formatFlags & kAudioFormatFlagIsFloat) != 0,
        .split = (formatFlags & kAudioFormatFlagIsNonInterleaved) != 0,
    };
}

// Whether the buffers are laid out exactly as the layout says: one per channel, or one interleaved, each full.
static inline BOOL SGAudioBuffersFit(const AudioBufferList *data, UInt32 frames, UInt32 channels, UInt32 bytes, BOOL split) {
    BOOL fits = split ? data->mNumberBuffers == channels : data->mNumberBuffers == 1 && data->mBuffers[0].mNumberChannels == channels;
    for (UInt32 b = 0; fits && b < data->mNumberBuffers; b++) {
        fits = data->mBuffers[b].mData && data->mBuffers[b].mDataByteSize == frames * bytes * (split ? 1 : channels);
    }
    return fits;
}

// The RemoteIO unit's output side (element 0, output scope), the hardware's, into `format`, and the side Spotify
// hands it (the input scope) into `client`. Answers whether the output is PCM of 16 or 32 bits a sample, float or
// signed integer.
static inline BOOL SGAudioReadOutputFormat(AudioUnit unit, AudioStreamBasicDescription *format, AudioStreamBasicDescription *client,
                                           OSStatus *status) {
    *format = (AudioStreamBasicDescription){0};
    *client = (AudioStreamBasicDescription){0};
    UInt32 size = sizeof *format;
    *status = AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, format, &size);
    size = sizeof *client;
    AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, client, &size);
    UInt32 bytes = format->mBitsPerChannel / 8;
    return *status == noErr && format->mFormatID == kAudioFormatLinearPCM && format->mSampleRate > 0 && format->mChannelsPerFrame >= 1
           && (bytes == 2 || bytes == 4) && ((format->mFormatFlags & kAudioFormatFlagIsFloat) || (format->mFormatFlags & kAudioFormatFlagIsSignedInteger));
}

// A format for the log.
static inline NSString *SGAudioFormatText(AudioStreamBasicDescription format) {
    if (format.mFormatID != kAudioFormatLinearPCM) {
        UInt32 code = format.mFormatID;
        char text[5] = {(char)(code >> 24), (char)(code >> 16), (char)(code >> 8), (char)code, 0};
        return [NSString stringWithFormat:@"'%@'", @(text)];
    }
    return [NSString stringWithFormat:@"%.0f Hz, %u channels, %u-bit %@%@", format.mSampleRate, (unsigned)format.mChannelsPerFrame,
            (unsigned)format.mBitsPerChannel, (format.mFormatFlags & kAudioFormatFlagIsFloat) ? @"float" : @"integer",
            (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) ? @", a buffer per channel" : @", interleaved"];
}
