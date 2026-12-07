#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#include <notify.h>
#include <unistd.h>
#include "../common/CC27Protocol.h"

@interface PSSpecifier : NSObject
- (id)propertyForKey:(NSString *)key;
- (void)setProperty:(id)value forKey:(NSString *)key;
@end

@interface PSListController : UIViewController
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (void)reloadSpecifiers;
- (PSSpecifier *)specifierForID:(NSString *)identifier;
- (void)reloadSpecifierID:(NSString *)identifier animated:(BOOL)animated;
@end

// Forward declarations
static NSString *CC27BackendStatusSummary(void);

static NSString *CC27BackendStatusSummary(void) {
    int token = -1;
    if (notify_register_check(CC27_STATUS_STATE_SLOT, &token) != NOTIFY_STATUS_OK || token < 0) {
        return @"等待重启用户空间载入 Metal 后端";
    }
    uint64_t raw = 0;
    uint32_t st = notify_get_state(token, &raw);
    notify_cancel(token);
    if (st != NOTIFY_STATUS_OK) {
        return @"等待重启用户空间载入 Metal 后端";
    }
    CC27BackendStatusCode code = CC27BackendStatusOffline;
    CC27PerfTier tier = CC27PerfTierBalanced;
    uint32_t pid = 0;
    if (!CC27UnpackStatusSlot(raw, &code, &tier, &pid)) {
        return @"等待重启用户空间载入 Metal 后端";
    }
    NSString *tierName = (tier == CC27PerfTierEco) ? @"节能 0.35x"
                       : ((tier == CC27PerfTierHigh) ? @"高画质 0.75x" : @"均衡 0.50x");
    switch (code) {
        case CC27BackendStatusReady:
            return [NSString stringWithFormat:@"在线 · Metal 单遍引擎（%@，PID %u）", tierName, pid];
        case CC27BackendStatusDisabled:
            return [NSString stringWithFormat:@"已暂停（已切换为原生，PID %u）", pid];
        case CC27BackendStatusSafeMode:
            return @"安全模式已触发（点下方重置后重启用户空间）";
        case CC27BackendStatusOffline:
        default:
            return @"离线（安装或更新后请手动重启用户空间）";
    }
}

@interface CC27RootListController : PSListController {
    NSArray *_specifiers;
}
@end

@implementation CC27RootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    PSSpecifier *statusSpec = [self specifierForID:@"CC27StatusCell"];
    if (statusSpec) {
        [statusSpec setProperty:CC27BackendStatusSummary() forKey:@"footerText"];
    }
    return _specifiers;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.navigationItem.title = @"iOS27控制中心";
    [self reloadSpecifiers];
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    NSString *path = @"/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist";
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:path];
    if (key && dict[key] != nil) {
        return dict[key];
    }
    return [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length || !value) return;
    NSString *path = @"/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist";
    NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
    dict[key] = value;
    [dict writeToFile:path atomically:YES];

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
