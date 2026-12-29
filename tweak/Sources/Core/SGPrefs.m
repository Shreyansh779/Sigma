#import "SGPrefs.h"
#import <os/lock.h>
#import <stdatomic.h>

// The settings as last read, NSNull for unset. Hooks on every layout pass read switches, and each
// NSUserDefaults lookup takes its lock and searches its domains; any write in the process empties the cache
// (NSUserDefaultsDidChangeNotification is posted on the writing thread before the write returns), so a value
// read through here is never staler than a direct read.
static os_unfair_lock sg_cacheLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, id> *sg_cache;
static uint64_t sg_cacheGeneration;   // moved on by every emptying, under the lock

static id stored(NSString *key) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sg_cache = [NSMutableDictionary dictionary];
        [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification object:nil queue:nil
                                                    usingBlock:^(NSNotification *note) {
            os_unfair_lock_lock(&sg_cacheLock);
            [sg_cache removeAllObjects];
            sg_cacheGeneration++;
            os_unfair_lock_unlock(&sg_cacheLock);
        }];
    });
    if (!key) return nil;
    os_unfair_lock_lock(&sg_cacheLock);
    id value = sg_cache[key];
    uint64_t generation = sg_cacheGeneration;
    os_unfair_lock_unlock(&sg_cacheLock);
    if (!value) {
        // Read outside the lock: NSUserDefaults may post the notification above, which takes it. A write that
        // landed meanwhile moved the generation on, and the value read before it is not kept.
        value = [NSUserDefaults.standardUserDefaults objectForKey:key] ?: NSNull.null;
        os_unfair_lock_lock(&sg_cacheLock);
        if (generation == sg_cacheGeneration) sg_cache[key] = value;
        os_unfair_lock_unlock(&sg_cacheLock);
    }
    return value == NSNull.null ? nil : value;
}

BOOL SGFlag(NSString *key, BOOL fallback) {
    id value = stored(key);
    if (value) return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : NO;
    return fallback && ![stored(SGKeyStock) boolValue];
}

BOOL SGEnabled(NSString *key) {
    return SGFlag(key, YES);
}

BOOL SGHidden(NSString *key) {
    return SGFlag(key, NO);
}

void SGSetEnabled(NSString *key, BOOL on) {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:key];
}

NSInteger SGInt(NSString *key, NSInteger fallback) {
    id value = stored(key);
    return [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : fallback;
}

void SGSetInt(NSString *key, NSInteger value) {
    [NSUserDefaults.standardUserDefaults setInteger:value forKey:key];
}

NSString *const SGFlagOverridePrefix = @"spotifyglass.flag.";

// Whether any override is stored: 0 not looked yet, 1 none, 2 there may be some. Spotify reads its flags by the
// hundred at launch and hardly anyone overrides one, so with none stored the defaults are not searched for each.
static _Atomic int sg_overrides;

static BOOL anyOverride(void) {
    if (!atomic_load(&sg_overrides)) {
        NSArray<NSString *> *keys = CFBridgingRelease(CFPreferencesCopyKeyList(kCFPreferencesCurrentApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
        int found = keys ? 1 : 2, unknown = 0;
        for (NSString *key in keys) if ([key hasPrefix:SGFlagOverridePrefix]) found = 2;
        atomic_compare_exchange_strong(&sg_overrides, &unknown, found);   // one set meanwhile has the last word
    }
    return atomic_load(&sg_overrides) == 2;
}

id SGFlagOverride(NSString *key) {
    if (!anyOverride()) return nil;
    return [NSUserDefaults.standardUserDefaults objectForKey:[SGFlagOverridePrefix stringByAppendingString:key]];
}

void SGSetFlagOverride(NSString *key, id value) {
    atomic_store(&sg_overrides, 2);
    key = [SGFlagOverridePrefix stringByAppendingString:key];
    if (value) [NSUserDefaults.standardUserDefaults setObject:value forKey:key];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
}

void SGMigrateKey(NSString *from, NSString *to) {
    NSUserDefaults *store = NSUserDefaults.standardUserDefaults;
    id value = [store objectForKey:from];
    if (!value || [store objectForKey:to]) return;
    [store setObject:value forKey:to];
    [store removeObjectForKey:from];
}

void SGRestartSpotify(void) {
    [NSUserDefaults.standardUserDefaults synchronize];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
}
