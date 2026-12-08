#import "CC27Preferences.h"
#include "../common/CC27Metrics.h"
#import <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>

// Forward declarations
static NSString *CC27ResolvePreferencesPlistPath(void);
static BOOL CC27ReadBoolFromDict(NSDictionary *dict, NSString *key, BOOL fallback);
static void CC27PrefsDarwinCallback(CFNotificationCenterRef center,
                                    void *observer,
                                    CFStringRef name,
                                    const void *object,
                                    CFDictionaryRef userInfo);

static NSString *CC27ResolvePreferencesPlistPath(void) {
    // Support RootHide jbroot as well as Rootless /var/jb and standard /var/mobile
    NSString *standardPath = @CC27_PREFS_PLIST_FALLBACK;
    if ([NSFileManager.defaultManager isReadableFileAtPath:standardPath]) {
        return standardPath;
    }
    Dl_info info = {};
    if (dladdr((const void *)&CC27ResolvePreferencesPlistPath, &info) && info.dli_fname) {
        NSString *dylibPath = [NSString stringWithUTF8String:info.dli_fname];
        NSRange range = [dylibPath rangeOfString:@"/Library/"];
        if (range.location != NSNotFound) {
            NSString *prefix = [dylibPath substringToIndex:range.location];
            NSString *candidate = [prefix stringByAppendingPathComponent:@"var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist"];
            if ([NSFileManager.defaultManager isReadableFileAtPath:candidate]) {
                return candidate;
            }
        }
    }
    return standardPath;
}

static BOOL CC27ReadBoolFromDict(NSDictionary *dict, NSString *key, BOOL fallback) {
    id val = dict[key];
    if ([val respondsToSelector:@selector(boolValue)]) {
        return [val boolValue];
    }
    return fallback;
}

static void CC27PrefsDarwinCallback(CFNotificationCenterRef center,
                                    void *observer,
                                    CFStringRef name,
                                    const void *object,
                                    CFDictionaryRef userInfo) {
    (void)center; (void)name; (void)object; (void)userInfo;
    CC27Preferences *prefs = (__bridge CC27Preferences *)observer;
    dispatch_async(dispatch_get_main_queue(), ^{
        [prefs reload];
    });
}

@interface CC27Preferences ()
@property (nonatomic, assign) CC27UserConfig config;
@end

@implementation CC27Preferences

+ (instancetype)sharedPreferences {
    static CC27Preferences *sInstance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sInstance = [[CC27Preferences alloc] init];
    });
    return sInstance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _config = (CC27UserConfig){
            .enabled = YES,
            .longPressBlankToEdit = YES,
            .showHeaderControls = YES,
            .showPageRail = YES,
            .enableVelocityStretch = YES,
        };
        [self reload];
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            (__bridge const void *)self,
            &CC27PrefsDarwinCallback,
            CFSTR(CC27_NOTIFY_PREFS_CHANGED),
            nullptr,
            CFNotificationSuspensionBehaviorDeliverImmediately);
    }
    return self;
}

- (CC27UserConfig)currentConfig {
    return self.config;
}

- (void)reload {
    CFStringRef domain = CFSTR(CC27_PREFS_DOMAIN);
    CFPreferencesAppSynchronize(domain);

    NSMutableDictionary *merged = [NSMutableDictionary dictionary];
    NSDictionary *diskDict = [NSDictionary dictionaryWithContentsOfFile:CC27ResolvePreferencesPlistPath()];
    if ([diskDict isKindOfClass:NSDictionary.class]) {
        [merged addEntriesFromDictionary:diskDict];
    }

    NSArray<NSString *> *keys = @[
        @"enabled",
        @"longPressBlankToEdit",
        @"showHeaderControls",
        @"showPageRail",
        @"enableVelocityStretch",
    ];
    for (NSString *k in keys) {
        CFPropertyListRef val = CFPreferencesCopyAppValue((__bridge CFStringRef)k, domain);
        if (val) {
            merged[k] = CFBridgingRelease(val);
        }
    }

    CC27UserConfig cfg;
    cfg.enabled               = CC27ReadBoolFromDict(merged, @"enabled", YES);
    cfg.longPressBlankToEdit  = CC27ReadBoolFromDict(merged, @"longPressBlankToEdit", YES);
    cfg.showHeaderControls    = CC27ReadBoolFromDict(merged, @"showHeaderControls", YES);
    cfg.showPageRail          = CC27ReadBoolFromDict(merged, @"showPageRail", YES);
    cfg.enableVelocityStretch = CC27ReadBoolFromDict(merged, @"enableVelocityStretch", YES);
    self.config = cfg;

    [NSNotificationCenter.defaultCenter postNotificationName:@CC27_NOTIFY_PREFS_CHANGED object:self];
}

- (void)setBoolValue:(BOOL)value forKey:(NSString *)key {
    if (!key.length) return;
    CFStringRef domain = CFSTR(CC27_PREFS_DOMAIN);
    CFPreferencesSetAppValue((__bridge CFStringRef)key, value ? kCFBooleanTrue : kCFBooleanFalse, domain);
    CFPreferencesAppSynchronize(domain);

    NSString *path = CC27ResolvePreferencesPlistPath();
    NSMutableDictionary *dict = [[NSDictionary dictionaryWithContentsOfFile:path] mutableCopy] ?: [NSMutableDictionary dictionary];
    dict[key] = @(value);
    [dict writeToFile:path atomically:YES];

    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR(CC27_NOTIFY_PREFS_CHANGED),
        nullptr,
        nullptr,
        true);
    [self reload];
}

- (void)postResetLayoutNotification {
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR(CC27_NOTIFY_RESET_LAYOUT),
        nullptr,
        nullptr,
        true);
}

@end
