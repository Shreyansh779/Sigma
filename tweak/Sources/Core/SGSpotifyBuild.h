#pragma once
#import <Foundation/Foundation.h>

static inline BOOL SGSpotifyUses92Architecture(void) {
    static BOOL uses92;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        uses92 = version && [version compare:@"9.2.0" options:NSNumericSearch] != NSOrderedAscending;
    });
    return uses92;
}
