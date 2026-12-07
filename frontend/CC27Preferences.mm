#import "CC27Preferences.h"
#import <CoreFoundation/CoreFoundation.h>
#import <os/lock.h>
#include <dlfcn.h>
#include <notify.h>
#include <math.h>

@interface CC27ObserverEntry : NSObject
@property (nonatomic, weak) id owner;
@property (nonatomic, copy) CC27SettingsChangedBlock block;
@end
@implementation CC27ObserverEntry
@end

namespace {

os_unfair_lock gPrefsLock = OS_UNFAIR_LOCK_INIT;
CC27SettingsSnapshot gSnapshot = {
    .enabled = YES,
    .glassEnabled = YES,
    .autoThermalGovernor = YES,
    .multiPageEnabled = YES,
    .headerControlsEnabled = YES,
    .editResizeEnabled = YES,
    .sheerBackdropEnabled = YES,
    .glassStyle = CC27GlassStyleFrost,
    .perfTier = CC27PerfTierBalanced,
    .refractionPct = 100.0f,
    .dispersionPct = 100.0f,
    .rimGlowPct = 100.0f,
    .rimShadePct = 100.0f,
    .clarityPct = 100.0f,
    .backdropBlurRadius = 10.0f,
};
BOOL gThrottled = NO;
NSMutableArray<CC27ObserverEntry *> *gObservers = nil;

// Forward declarations (every static function declared before first use)
static BOOL ReadBoolPref(NSDictionary *d, NSString *key, BOOL fallback);
static float ReadFloatPref(NSDictionary *d, NSString *key, float fallback, float lo, float hi);
static NSInteger ReadIntPref(NSDictionary *d, NSString *key, NSInteger fallback, NSInteger lo, NSInteger hi);
static NSDictionary *LoadPrefsFile(void);
static BOOL ComputeThrottledState(BOOL autoGovernor);
static void NotifyObserversMain(void);
static void ReloadSnapshotLocked(void);
static void DarwinPrefsCallback(CFNotificationCenterRef, void *, CFStringRef, const void *, CFDictionaryRef);
static void RefreshGovernorState(void);

static BOOL ReadBoolPref(NSDictionary *d, NSString *key, BOOL fallback) {
    id v = d[key];
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : fallback;
}

static float ReadFloatPref(NSDictionary *d, NSString *key, float fallback, float lo, float hi) {
    id v = d[key];
    if (![v respondsToSelector:@selector(floatValue)]) return fallback;
    float f = [v floatValue];
    if (!isfinite(f)) return fallback;
    return fminf(fmaxf(f, lo), hi);
}

static NSInteger ReadIntPref(NSDictionary *d, NSString *key, NSInteger fallback, NSInteger lo, NSInteger hi) {
    id v = d[key];
    if (![v respondsToSelector:@selector(integerValue)]) return fallback;
    NSInteger n = [v integerValue];
    if (n < lo) return lo;
    if (n > hi) return hi;
    return n;
}

static NSDictionary *LoadPrefsFile(void) {
    NSString *resolved = CC27ResolveRootPath(@"/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist");
    NSDictionary *d = resolved ? [NSDictionary dictionaryWithContentsOfFile:resolved] : nil;
    if ([d isKindOfClass:NSDictionary.class]) return d;
    NSDictionary *fb = [NSDictionary dictionaryWithContentsOfFile:@"/var/jb/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist"];
    return [fb isKindOfClass:NSDictionary.class] ? fb : @{};
}

static BOOL ComputeThrottledState(BOOL autoGovernor) {
    if (!autoGovernor) return NO;
    NSProcessInfoThermalState thermal = NSProcessInfo.processInfo.thermalState;
    if (thermal == NSProcessInfoThermalStateSerious || thermal == NSProcessInfoThermalStateCritical) {
        return YES;
    }
    if ([NSThread isMainThread]) {
        for (UIScreen *screen in UIScreen.screens) {
            if (screen.isCaptured) return YES;
        }
    } else if (UIScreen.mainScreen.isCaptured) {
        return YES;
    }
    return NO;
}

static void NotifyObserversMain(void) {
    CC27SettingsSnapshot snap;
    BOOL throttled;
    NSArray<CC27ObserverEntry *> *copy = nil;

    os_unfair_lock_lock(&gPrefsLock);
    snap = gSnapshot;
    throttled = gThrottled;
    if (gObservers.count > 0) {
        NSMutableArray<CC27ObserverEntry *> *alive = [NSMutableArray arrayWithCapacity:gObservers.count];
        for (CC27ObserverEntry *e in gObservers) {
            if (e.owner && e.block) [alive addObject:e];
        }
        gObservers = alive;
        copy = [alive copy];
    }
    os_unfair_lock_unlock(&gPrefsLock);

    if (copy.count == 0) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        for (CC27ObserverEntry *e in copy) {
            if (e.owner && e.block) {
                e.block(snap, throttled);
            }
        }
    });
}

static void ReloadSnapshotLocked(void) {
    NSDictionary *d = LoadPrefsFile();
    CC27SettingsSnapshot next{};
    next.enabled = ReadBoolPref(d, @"CC27.Enabled", YES);
    next.glassEnabled = ReadBoolPref(d, @"CC27.GlassEnabled", YES);
    next.autoThermalGovernor = ReadBoolPref(d, @"CC27.AutoThermalGovernor", YES);
    next.multiPageEnabled = ReadBoolPref(d, @"CC27.MultiPageEnabled", YES);
    next.headerControlsEnabled = ReadBoolPref(d, @"CC27.HeaderControlsEnabled", YES);
    next.editResizeEnabled = ReadBoolPref(d, @"CC27.EditResizeEnabled", YES);
    next.sheerBackdropEnabled = ReadBoolPref(d, @"CC27.SheerBackdropEnabled", YES);
    next.glassStyle = (CC27GlassStyle)ReadIntPref(d, @"CC27.GlassStyle", CC27GlassStyleFrost, 0, CC27GlassStyleGallery);
    next.perfTier = (CC27PerfTier)ReadIntPref(d, @"CC27.PerfTier", CC27PerfTierBalanced, 0, CC27PerfTierHigh);
    next.refractionPct = ReadFloatPref(d, @"CC27.Refraction", 100.0f, 0.0f, 200.0f);
    next.dispersionPct = ReadFloatPref(d, @"CC27.Dispersion", 100.0f, 0.0f, 200.0f);
    next.rimGlowPct = ReadFloatPref(d, @"CC27.RimGlow", 100.0f, 0.0f, 200.0f);
    next.rimShadePct = ReadFloatPref(d, @"CC27.RimShade", 100.0f, 0.0f, 200.0f);
    next.clarityPct = ReadFloatPref(d, @"CC27.Clarity", 100.0f, 0.0f, 200.0f);
    next.backdropBlurRadius = ReadFloatPref(d, @"CC27.BackdropBlur", 10.0f, 0.0f, 30.0f);
    gSnapshot = next;
    gThrottled = ComputeThrottledState(next.autoThermalGovernor);
}

static void DarwinPrefsCallback(CFNotificationCenterRef, void *, CFStringRef, const void *, CFDictionaryRef) {
    os_unfair_lock_lock(&gPrefsLock);
    ReloadSnapshotLocked();
    os_unfair_lock_unlock(&gPrefsLock);
    NotifyObserversMain();
}

static void RefreshGovernorState(void) {
    BOOL changed = NO;
    os_unfair_lock_lock(&gPrefsLock);
    BOOL next = ComputeThrottledState(gSnapshot.autoThermalGovernor);
    if (next != gThrottled) {
        gThrottled = next;
        changed = YES;
    }
    os_unfair_lock_unlock(&gPrefsLock);
    if (changed) NotifyObserversMain();
}

} // namespace

NSString *CC27ResolveRootPath(NSString *path) {
    if (!path.length) return path;
    using RootFn = const char *(*)(const char *);
    static RootFn sRootFn = nullptr;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sRootFn = (RootFn)dlsym(RTLD_DEFAULT, "jbroot");
    });
    if (sRootFn) {
        const char *r = sRootFn(path.UTF8String);
        if (r && r[0]) return [NSString stringWithUTF8String:r];
    }
    if ([[NSFileManager defaultManager] fileExistsAtPath:path]) return path;
    NSString *jb = [@"/var/jb" stringByAppendingString:path];
    if ([[NSFileManager defaultManager] fileExistsAtPath:jb]) return jb;
    return path;
}

NSString *CC27AssetsBundlePath(void) {
    return CC27ResolveRootPath(@"/Library/Application Support/iOS27ControlCenter/CC27Assets.bundle");
}

void CC27PreferencesBootstrap(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        os_unfair_lock_lock(&gPrefsLock);
        gObservers = [NSMutableArray array];
        ReloadSnapshotLocked();
        os_unfair_lock_unlock(&gPrefsLock);

        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nullptr,
            &DarwinPrefsCallback,
            CFSTR(CC27_NOTIFY_PREFS_CHANGED),
            nullptr,
            CFNotificationSuspensionBehaviorDeliverImmediately);

        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nullptr,
            &DarwinPrefsCallback,
            CFSTR(CC27_NOTIFY_PARAMS_RELOAD),
            nullptr,
            CFNotificationSuspensionBehaviorDeliverImmediately);

        // Zero-deadlock observers: always queue:nil + async dispatch
        [NSNotificationCenter.defaultCenter addObserverForName:NSProcessInfoThermalStateDidChangeNotification
                                                        object:nil
                                                         queue:nil
                                                    usingBlock:^(__unused NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{ RefreshGovernorState(); });
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIScreenCapturedDidChangeNotification
                                                        object:nil
                                                         queue:nil
                                                    usingBlock:^(__unused NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{ RefreshGovernorState(); });
        }];
    });
}

CC27SettingsSnapshot CC27CurrentSettings(void) {
    CC27PreferencesBootstrap();
    os_unfair_lock_lock(&gPrefsLock);
    CC27SettingsSnapshot s = gSnapshot;
    os_unfair_lock_unlock(&gPrefsLock);
    return s;
}

BOOL CC27IsThermalOrRecordingThrottled(void) {
    CC27PreferencesBootstrap();
    os_unfair_lock_lock(&gPrefsLock);
    BOOL t = gThrottled;
    os_unfair_lock_unlock(&gPrefsLock);
    return t;
}

float CC27EffectiveBackdropScale(void) {
    CC27SettingsSnapshot s = CC27CurrentSettings();
    return CC27BackdropScaleForTier(s.perfTier, CC27IsThermalOrRecordingThrottled());
}

CC27BackendStatusCode CC27ReadBackendStatus(CC27PerfTier *outTier, uint32_t *outPid) {
    int token = -1;
    if (notify_register_check(CC27_STATUS_STATE_SLOT, &token) != NOTIFY_STATUS_OK || token < 0) {
        return CC27BackendStatusOffline;
    }
    uint64_t raw = 0;
    uint32_t st = notify_get_state(token, &raw);
    notify_cancel(token);
    if (st != NOTIFY_STATUS_OK) return CC27BackendStatusOffline;

    CC27BackendStatusCode code = CC27BackendStatusOffline;
    CC27PerfTier tier = CC27PerfTierBalanced;
    uint32_t pid = 0;
    if (!CC27UnpackStatusSlot(raw, &code, &tier, &pid)) return CC27BackendStatusOffline;
    if (outTier) *outTier = tier;
    if (outPid) *outPid = pid;
    return code;
}

void CC27AddSettingsObserver(id owner, CC27SettingsChangedBlock block) {
    if (!owner || !block) return;
    CC27PreferencesBootstrap();
    CC27ObserverEntry *entry = [CC27ObserverEntry new];
    entry.owner = owner;
    entry.block = block;
    os_unfair_lock_lock(&gPrefsLock);
    [gObservers addObject:entry];
    os_unfair_lock_unlock(&gPrefsLock);
}

void CC27PostPreferencesChanged(void) {
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR(CC27_NOTIFY_PREFS_CHANGED),
        nullptr,
        nullptr,
        true);
}
