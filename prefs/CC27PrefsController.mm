#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#include "../common/CC27Metrics.h"
#include <dlfcn.h>

// Forward declarations
static NSString *CC27PrefsPlistPath(void);
static void CC27PostDarwinNotify(CFStringRef name);

@interface PSListController : UIViewController
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (id)readPreferenceValue:(id)specifier;
- (void)setPreferenceValue:(id)value specifier:(id)specifier;
@end

static NSString *CC27PrefsPlistPath(void) {
    NSString *stdPath = @CC27_PREFS_PLIST_FALLBACK;
    if ([NSFileManager.defaultManager isWritableFileAtPath:stdPath.stringByDeletingLastPathComponent]) {
        return stdPath;
    }
    Dl_info info = {};
    if (dladdr((const void *)&CC27PrefsPlistPath, &info) && info.dli_fname) {
        NSString *p = [NSString stringWithUTF8String:info.dli_fname];
        NSRange r = [p rangeOfString:@"/Library/"];
        if (r.location != NSNotFound) {
            return [[p substringToIndex:r.location] stringByAppendingPathComponent:@"var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist"];
        }
    }
    return stdPath;
}

static void CC27PostDarwinNotify(CFStringRef name) {
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        name,
        nullptr,
        nullptr,
        true);
}

// IMPORTANT: Do NOT declare a shadowing _specifiers ivar; use KVC exclusively on superclass PSListController!
@interface CC27PrefsController : PSListController
@end

@implementation CC27PrefsController

- (NSArray *)specifiers {
    NSArray *existing = nil;
    @try {
        existing = [self valueForKey:@"_specifiers"];
    } @catch (__unused NSException *ex) {}
    if (!existing) {
        existing = [self loadSpecifiersFromPlistName:@"Root" target:self];
        if (existing) {
            @try {
                [self setValue:existing forKey:@"_specifiers"];
            } @catch (__unused NSException *ex) {}
        }
    }
    return existing;
}

- (id)readPreferenceValue:(id)specifier {
    NSString *key = nil;
    id defVal = nil;
    if ([specifier respondsToSelector:@selector(propertyForKey:)]) {
        key = ((id (*)(id, SEL, id))objc_msgSend)(specifier, @selector(propertyForKey:), @"key");
        defVal = ((id (*)(id, SEL, id))objc_msgSend)(specifier, @selector(propertyForKey:), @"default");
    }
    if (!key.length) return defVal;

    CFStringRef domain = CFSTR(CC27_PREFS_DOMAIN);
    CFPreferencesAppSynchronize(domain);
    CFPropertyListRef cfVal = CFPreferencesCopyAppValue((__bridge CFStringRef)key, domain);
    if (cfVal) {
        return CFBridgingRelease(cfVal);
    }
    NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:CC27PrefsPlistPath()];
    if ([disk isKindOfClass:NSDictionary.class] && disk[key] != nil) {
        return disk[key];
    }
    return defVal;
}

- (void)setPreferenceValue:(id)value specifier:(id)specifier {
    NSString *key = nil;
    if ([specifier respondsToSelector:@selector(propertyForKey:)]) {
        key = ((id (*)(id, SEL, id))objc_msgSend)(specifier, @selector(propertyForKey:), @"key");
    }
    if (!key.length) return;

    CFStringRef domain = CFSTR(CC27_PREFS_DOMAIN);
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value, domain);
    CFPreferencesAppSynchronize(domain);

    NSString *path = CC27PrefsPlistPath();
    NSMutableDictionary *disk = [[NSDictionary dictionaryWithContentsOfFile:path] mutableCopy] ?: [NSMutableDictionary dictionary];
    if (value) {
        disk[key] = value;
    } else {
        [disk removeObjectForKey:key];
    }
    [disk writeToFile:path atomically:YES];
    CC27PostDarwinNotify(CFSTR(CC27_NOTIFY_PREFS_CHANGED));
}

- (void)resetLayoutAction:(id)specifier {
    (void)specifier;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"重置为 27.3 默认布局？"
                                                                   message:@"将恢复常用、媒体、连接三页默认排列，不会影响其他插件。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"重置" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *a) {
        CC27PostDarwinNotify(CFSTR(CC27_NOTIFY_RESET_LAYOUT));
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)respringAction:(id)specifier {
    (void)specifier;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"注销桌面 (Respring)？"
                                                                   message:@"重新加载 SpringBoard 使控制中心改动立即生效。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"注销" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *a) {
        Class fbCls = NSClassFromString(@"FBSystemService");
        if (fbCls && [fbCls respondsToSelector:@selector(sharedInstance)]) {
            id svc = ((id (*)(id, SEL))objc_msgSend)(fbCls, @selector(sharedInstance));
            SEL exitSel = NSSelectorFromString(@"exitAndRelaunch:");
            if (svc && [svc respondsToSelector:exitSel]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(svc, exitSel, YES);
                return;
            }
        }
        exit(0);
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
