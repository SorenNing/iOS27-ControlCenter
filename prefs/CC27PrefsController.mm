#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <notify.h>
#include <unistd.h>
#include "../common/CC27Protocol.h"

@interface PSSpecifier : NSObject
- (id)propertyForKey:(NSString *)key;
- (void)setProperty:(id)value forKey:(NSString *)key;
@end

@interface PSListController : UIViewController
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (void)reloadSpecifier:(PSSpecifier *)specifier animated:(BOOL)animated;
@end

// Forward declarations (every static function declared before first use)
static NSString *CC27PrefsFilePath(void);
static NSString *CC27BackendStatusSummary(void);

static NSString *CC27PrefsFilePath(void) {
    const char *plain = "/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist";
    using RootFn = const char *(*)(const char *);
    static RootFn sRootFn = nullptr;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sRootFn = (RootFn)dlsym(RTLD_DEFAULT, "jbroot");
    });
    if (sRootFn) {
        const char *resolved = sRootFn(plain);
        if (resolved && resolved[0]) {
            return [NSString stringWithUTF8String:resolved];
        }
    }
    if ([[NSFileManager defaultManager] fileExistsAtPath:@"/var/jb/var/mobile/Library/Preferences"]) {
        return @"/var/jb/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist";
    }
    return @"/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist";
}

static NSString *CC27BackendStatusSummary(void) {
    int token = -1;
    if (notify_register_check(CC27_STATUS_STATE_SLOT, &token) != NOTIFY_STATUS_OK || token < 0) {
        return @"状态：等待重启用户空间载入 Metal 后端";
    }
    uint64_t raw = 0;
    uint32_t st = notify_get_state(token, &raw);
    notify_cancel(token);
    if (st != NOTIFY_STATUS_OK) {
        return @"状态：等待重启用户空间载入 Metal 后端";
    }
    CC27BackendStatusCode code = CC27BackendStatusOffline;
    CC27PerfTier tier = CC27PerfTierBalanced;
    uint32_t pid = 0;
    if (!CC27UnpackStatusSlot(raw, &code, &tier, &pid)) {
        return @"状态：等待重启用户空间载入 Metal 后端";
    }
    NSString *tierName = (tier == CC27PerfTierEco) ? @"节能 0.35x"
                       : ((tier == CC27PerfTierHigh) ? @"高画质 0.75x" : @"均衡 0.50x");
    switch (code) {
        case CC27BackendStatusReady:
            return [NSString stringWithFormat:@"状态：在线 · Metal 单遍引擎（%@，PID %u）", tierName, pid];
        case CC27BackendStatusDisabled:
            return [NSString stringWithFormat:@"状态：已暂停（已切换为原生，PID %u）", pid];
        case CC27BackendStatusSafeMode:
            return @"状态：安全模式已触发（点下方重置后重启用户空间）";
        case CC27BackendStatusOffline:
        default:
            return @"状态：离线（安装或更新后请手动重启用户空间）";
    }
}

// IMPORTANT: Do NOT declare a shadowing `_specifiers` ivar here!
// Use KVC against PSListController's own `_specifiers` ivar and NEVER re-enter
// specifier lookup inside `-specifiers` (causes infinite recursion).
@interface CC27RootListController : PSListController
@property (nonatomic, assign) BOOL cc27DidAppearOnce;
@end

@implementation CC27RootListController

- (void)cc27_updateStatusFooterInArray:(NSArray *)specs {
    if (![specs isKindOfClass:NSArray.class]) return;
    NSString *summary = CC27BackendStatusSummary();
    for (PSSpecifier *sp in specs) {
        id ident = [sp propertyForKey:@"id"];
        if ([ident isKindOfClass:NSString.class] && [(NSString *)ident isEqualToString:@"CC27StatusCell"]) {
            [sp setProperty:summary forKey:@"footerText"];
            break;
        }
    }
}

- (NSArray *)specifiers {
    NSArray *existing = nil;
    @try {
        existing = [self valueForKey:@"_specifiers"];
    } @catch (__unused NSException *ex) {
        existing = nil;
    }
    if (!existing) {
        NSArray *loaded = [self loadSpecifiersFromPlistName:@"Root" target:self];
        [self cc27_updateStatusFooterInArray:loaded];
        @try {
            [self setValue:loaded forKey:@"_specifiers"];
        } @catch (__unused NSException *ex) {
        }
        return loaded;
    }
    [self cc27_updateStatusFooterInArray:existing];
    return existing;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.navigationItem.title = @"iOS27控制中心";
    if (self.cc27DidAppearOnce) {
        NSArray *existing = nil;
        @try {
            existing = [self valueForKey:@"_specifiers"];
        } @catch (__unused NSException *ex) {
            existing = nil;
        }
        if (existing.count > 0) {
            [self cc27_updateStatusFooterInArray:existing];
            for (PSSpecifier *sp in existing) {
                id ident = [sp propertyForKey:@"id"];
                if ([ident isKindOfClass:NSString.class] && [(NSString *)ident isEqualToString:@"CC27StatusCell"]) {
                    [self reloadSpecifier:sp animated:NO];
                    break;
                }
            }
        }
    }
    self.cc27DidAppearOnce = YES;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    NSString *path = CC27PrefsFilePath();
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:path];
    if (!dict) {
        dict = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist"];
    }
    if (key && dict[key] != nil) {
        return dict[key];
    }
    return [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length || !value) return;
    NSString *path = CC27PrefsFilePath();
    NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithContentsOfFile:path]
        ?: [NSMutableDictionary dictionaryWithContentsOfFile:@"/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist"]
        ?: [NSMutableDictionary dictionary];
    dict[key] = value;
    [dict writeToFile:path atomically:YES];
    if (![path isEqualToString:@"/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist"]) {
        [dict writeToFile:@"/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist" atomically:YES];
    }

    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR(CC27_NOTIFY_PREFS_CHANGED),
        nullptr,
        nullptr,
        true);
}

- (void)resetLayoutTapped:(id)sender {
    (void)sender;
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR(CC27_NOTIFY_RESET_LAYOUT),
        nullptr,
        nullptr,
        true);
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"已重置布局"
                                                                message:@"iOS27控制中心页面与网格已恢复默认设置。"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)resetSafeModeTapped:(id)sender {
    (void)sender;
    unlink(CC27_BACKBOARD_GUARD_PATH);
    unlink(CC27_IDENTITY_PROBE_PATH);
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR(CC27_NOTIFY_RESET_GUARD),
        nullptr,
        nullptr,
        true);
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"已清除安全模式标记"
                                                                message:@"请手动执行一次重启用户空间（Userspace Reboot）以重新加载液态玻璃后端。"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
