#import "CC27ControlActions.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <math.h>

// Forward declarations
static UIImage *CC27RenderPowerGlyph(CGFloat pt);
static UIImage *CC27SymbolOrFallback(NSString *symbolName, CGFloat pt, CC27ControlKind kind);
static id CC27SafeSharedInstance(NSString *className, NSString *selectorName);

static UIImage *CC27RenderPowerGlyph(CGFloat pt) {
    CGSize sz = CGSizeMake(pt, pt);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    UIImage *img = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGContextSetStrokeColorWithColor(c, UIColor.whiteColor.CGColor);
        CGContextSetLineWidth(c, MAX(pt * 0.11, 1.8));
        CGContextSetLineCap(c, kCGLineCapRound);

        CGPoint center = CGPointMake(pt * 0.5, pt * 0.54);
        CGFloat r = pt * 0.34;
        // Open ring at top (-52 deg to +232 deg)
        CGContextAddArc(c, center.x, center.y, r, -M_PI_2 + 0.62, M_PI * 1.5 - 0.62, 0);
        CGContextStrokePath(c);

        // Vertical power stem
        CGContextMoveToPoint(c, center.x, pt * 0.13);
        CGContextAddLineToPoint(c, center.x, center.y - r * 0.12);
        CGContextStrokePath(c);
    }];
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *CC27SymbolOrFallback(NSString *symbolName, CGFloat pt, CC27ControlKind kind) {
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:pt
                                                                                      weight:UIImageSymbolWeightSemibold];
    UIImage *img = [UIImage systemImageNamed:symbolName withConfiguration:cfg];
    if (img) return img;
    if (kind == CC27ControlKindPowerMenu) {
        return CC27RenderPowerGlyph(pt);
    }
    return [UIImage systemImageNamed:@"circle.fill" withConfiguration:cfg] ?: CC27RenderPowerGlyph(pt);
}

static id CC27SafeSharedInstance(NSString *className, NSString *selectorName) {
    Class cls = NSClassFromString(className);
    SEL sel = NSSelectorFromString(selectorName);
    if (!cls || ![cls respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(cls, sel);
}

@implementation CC27ControlActions

+ (NSString *)displayTitleForKind:(CC27ControlKind)kind {
    switch (kind) {
        case CC27ControlKindWiFi:            return @"无线局域网";
        case CC27ControlKindBluetooth:       return @"蓝牙";
        case CC27ControlKindCellular:        return @"蜂窝数据";
        case CC27ControlKindAirDrop:         return @"隔空投送";
        case CC27ControlKindHotspot:         return @"个人热点";
        case CC27ControlKindAirplane:        return @"飞行模式";
        case CC27ControlKindLowPower:        return @"低电量模式";
        case CC27ControlKindDarkMode:        return @"深色外观";
        case CC27ControlKindOrientationLock: return @"竖排方向锁定";
        case CC27ControlKindPowerMenu:       return @"电源菜单";
    }
    return @"控制项";
}

+ (UIImage *)glyphImageForKind:(CC27ControlKind)kind active:(BOOL)active pointSize:(CGFloat)pt {
    switch (kind) {
        case CC27ControlKindWiFi:            return CC27SymbolOrFallback(active ? @"wifi" : @"wifi.slash", pt, kind);
        case CC27ControlKindBluetooth:       return CC27SymbolOrFallback(@"wave.3.right.circle.fill", pt, kind);
        case CC27ControlKindCellular:        return CC27SymbolOrFallback(@"antenna.radiowaves.left.and.right", pt, kind);
        case CC27ControlKindAirDrop:         return CC27SymbolOrFallback(@"airplayaudio", pt, kind);
        case CC27ControlKindHotspot:         return CC27SymbolOrFallback(@"personalhotspot", pt, kind);
        case CC27ControlKindAirplane:        return CC27SymbolOrFallback(@"airplane", pt, kind);
        case CC27ControlKindLowPower:        return CC27SymbolOrFallback(@"battery.25", pt, kind);
        case CC27ControlKindDarkMode:        return CC27SymbolOrFallback(@"circle.lefthalf.filled", pt, kind);
        case CC27ControlKindOrientationLock: return CC27SymbolOrFallback(@"lock.rotation", pt, kind);
        case CC27ControlKindPowerMenu:       return CC27SymbolOrFallback(@"power", pt, kind);
    }
    return CC27RenderPowerGlyph(pt);
}

+ (UIColor *)activeTintForKind:(CC27ControlKind)kind {
    switch (kind) {
        case CC27ControlKindWiFi:
        case CC27ControlKindBluetooth:
        case CC27ControlKindAirDrop:         return UIColor.systemBlueColor;
        case CC27ControlKindCellular:
        case CC27ControlKindHotspot:         return UIColor.systemGreenColor;
        case CC27ControlKindAirplane:        return UIColor.systemOrangeColor;
        case CC27ControlKindLowPower:        return UIColor.systemYellowColor;
        case CC27ControlKindDarkMode:        return UIColor.systemIndigoColor;
        case CC27ControlKindOrientationLock: return UIColor.systemRedColor;
        case CC27ControlKindPowerMenu:       return UIColor.systemRedColor;
    }
    return UIColor.systemBlueColor;
}

+ (BOOL)isControlActive:(CC27ControlKind)kind {
    switch (kind) {
        case CC27ControlKindWiFi: {
            id mgr = CC27SafeSharedInstance(@"SBWiFiManager", @"sharedInstance");
            SEL sel = NSSelectorFromString(@"wiFiEnabled");
            if (mgr && [mgr respondsToSelector:sel]) return ((BOOL (*)(id, SEL))objc_msgSend)(mgr, sel);
            return NO;
        }
        case CC27ControlKindBluetooth: {
            id mgr = CC27SafeSharedInstance(@"BluetoothManager", @"sharedInstance");
            SEL sel = NSSelectorFromString(@"enabled");
            if (mgr && [mgr respondsToSelector:sel]) return ((BOOL (*)(id, SEL))objc_msgSend)(mgr, sel);
            return NO;
        }
        case CC27ControlKindLowPower:
            return NSProcessInfo.processInfo.isLowPowerModeEnabled;
        case CC27ControlKindDarkMode:
            return UITraitCollection.currentTraitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
        case CC27ControlKindOrientationLock: {
            id mgr = CC27SafeSharedInstance(@"SBOrientationLockManager", @"sharedInstance");
            SEL sel = NSSelectorFromString(@"isUserLocked");
            if (mgr && [mgr respondsToSelector:sel]) return ((BOOL (*)(id, SEL))objc_msgSend)(mgr, sel);
            return NO;
        }
        case CC27ControlKindAirplane: {
            id mgr = CC27SafeSharedInstance(@"SBAirplaneModeController", @"sharedInstance");
            SEL sel = NSSelectorFromString(@"isInAirplaneMode");
            if (mgr && [mgr respondsToSelector:sel]) return ((BOOL (*)(id, SEL))objc_msgSend)(mgr, sel);
            return NO;
        }
        default:
            return NO;
    }
}

+ (void)toggleControl:(CC27ControlKind)kind fromPresenter:(UIViewController *)presenter {
    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [haptic impactOccurred];

    switch (kind) {
        case CC27ControlKindWiFi: {
            id mgr = CC27SafeSharedInstance(@"SBWiFiManager", @"sharedInstance");
            SEL getSel = NSSelectorFromString(@"wiFiEnabled");
            SEL setSel = NSSelectorFromString(@"setWiFiEnabled:");
            if (mgr && [mgr respondsToSelector:getSel] && [mgr respondsToSelector:setSel]) {
                BOOL cur = ((BOOL (*)(id, SEL))objc_msgSend)(mgr, getSel);
                ((void (*)(id, SEL, BOOL))objc_msgSend)(mgr, setSel, !cur);
            }
            break;
        }
        case CC27ControlKindBluetooth: {
            id mgr = CC27SafeSharedInstance(@"BluetoothManager", @"sharedInstance");
            SEL getSel = NSSelectorFromString(@"enabled");
            SEL setSel = NSSelectorFromString(@"setEnabled:");
            if (mgr && [mgr respondsToSelector:getSel] && [mgr respondsToSelector:setSel]) {
                BOOL cur = ((BOOL (*)(id, SEL))objc_msgSend)(mgr, getSel);
                ((void (*)(id, SEL, BOOL))objc_msgSend)(mgr, setSel, !cur);
                SEL powSel = NSSelectorFromString(@"setPowered:");
                if ([mgr respondsToSelector:powSel]) {
                    ((void (*)(id, SEL, BOOL))objc_msgSend)(mgr, powSel, !cur);
                }
            }
            break;
        }
        case CC27ControlKindAirplane: {
            id mgr = CC27SafeSharedInstance(@"SBAirplaneModeController", @"sharedInstance");
            SEL getSel = NSSelectorFromString(@"isInAirplaneMode");
            SEL setSel = NSSelectorFromString(@"setInAirplaneMode:");
            if (mgr && [mgr respondsToSelector:getSel] && [mgr respondsToSelector:setSel]) {
                BOOL cur = ((BOOL (*)(id, SEL))objc_msgSend)(mgr, getSel);
                ((void (*)(id, SEL, BOOL))objc_msgSend)(mgr, setSel, !cur);
            }
            break;
        }
        case CC27ControlKindLowPower: {
            id saver = CC27SafeSharedInstance(@"_CDBatterySaver", @"batterySaver");
            SEL setSel = NSSelectorFromString(@"setPowerMode:error:");
            if (saver && [saver respondsToSelector:setSel]) {
                NSInteger nextMode = NSProcessInfo.processInfo.isLowPowerModeEnabled ? 0 : 1;
                NSError *err = nil;
                ((BOOL (*)(id, SEL, NSInteger, NSError **))objc_msgSend)(saver, setSel, nextMode, &err);
            }
            break;
        }
        case CC27ControlKindDarkMode: {
            Class styleCls = NSClassFromString(@"UISUserInterfaceStyleMode");
            if (styleCls) {
                id mode = [[styleCls alloc] init];
                SEL getSel = NSSelectorFromString(@"modeValue");
                SEL setSel = NSSelectorFromString(@"setModeValue:");
                if ([mode respondsToSelector:getSel] && [mode respondsToSelector:setSel]) {
                    NSInteger cur = ((NSInteger (*)(id, SEL))objc_msgSend)(mode, getSel);
                    ((void (*)(id, SEL, NSInteger))objc_msgSend)(mode, setSel, cur == 2 ? 1 : 2);
                }
            }
            break;
        }
        case CC27ControlKindOrientationLock: {
            id mgr = CC27SafeSharedInstance(@"SBOrientationLockManager", @"sharedInstance");
            SEL isSel = NSSelectorFromString(@"isUserLocked");
            SEL lockSel = NSSelectorFromString(@"lock");
            SEL unlockSel = NSSelectorFromString(@"unlock");
            if (mgr && [mgr respondsToSelector:isSel]) {
                BOOL locked = ((BOOL (*)(id, SEL))objc_msgSend)(mgr, isSel);
                if (locked && [mgr respondsToSelector:unlockSel]) {
                    ((void (*)(id, SEL))objc_msgSend)(mgr, unlockSel);
                } else if (!locked && [mgr respondsToSelector:lockSel]) {
                    ((void (*)(id, SEL))objc_msgSend)(mgr, lockSel);
                }
            }
            break;
        }
        case CC27ControlKindCellular: {
            using SetDataFn = void (*)(Boolean);
            using GetDataFn = Boolean (*)(void);
            void *h = dlopen("/System/Library/Frameworks/CoreTelephony.framework/CoreTelephony", RTLD_LAZY);
            if (h) {
                GetDataFn getFn = (GetDataFn)dlsym(h, "CTCellularDataPlanGetIsEnabled");
                SetDataFn setFn = (SetDataFn)dlsym(h, "CTCellularDataPlanSetIsEnabled");
                if (getFn && setFn) setFn(!getFn());
            }
            break;
        }
        case CC27ControlKindPowerMenu:
            [self presentPowerActionSheetFrom:presenter];
            break;
        default:
            break;
    }
}

+ (void)presentPowerActionSheetFrom:(UIViewController *)presenter {
    // Prefer native SpringBoard power-down slider when available (exact 27.3 power button behavior)
    id sb = UIApplication.sharedApplication;
    SEL powerDownSel = NSSelectorFromString(@"_presentPowerDownTransientOverlay");
    if ([sb respondsToSelector:powerDownSel]) {
        ((void (*)(id, SEL))objc_msgSend)(sb, powerDownSel);
        return;
    }
    id mgr = CC27SafeSharedInstance(@"SBPowerDownViewController", @"alloc");
    (void)mgr;

    if (!presenter) return;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"电源操作"
                                                                   message:@"长按 27.3 电源按钮触发"
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"锁定屏幕"
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *a) {
        SEL lockSel = NSSelectorFromString(@"_simulateLockButtonPress");
        if ([sb respondsToSelector:lockSel]) ((void (*)(id, SEL))objc_msgSend)(sb, lockSel);
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:sheet animated:YES completion:nil];
}

@end
