#pragma once
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, CC27ControlKind) {
    CC27ControlKindWiFi = 0,
    CC27ControlKindBluetooth,
    CC27ControlKindCellular,
    CC27ControlKindAirDrop,
    CC27ControlKindHotspot,
    CC27ControlKindAirplane,
    CC27ControlKindLowPower,
    CC27ControlKindDarkMode,
    CC27ControlKindOrientationLock,
    CC27ControlKindPowerMenu,
};

@interface CC27ControlActions : NSObject

+ (NSString *)displayTitleForKind:(CC27ControlKind)kind;
+ (UIImage *)glyphImageForKind:(CC27ControlKind)kind active:(BOOL)active pointSize:(CGFloat)pt;
+ (UIColor *)activeTintForKind:(CC27ControlKind)kind;
+ (BOOL)isControlActive:(CC27ControlKind)kind;
+ (void)toggleControl:(CC27ControlKind)kind fromPresenter:(UIViewController * _Nullable)presenter;
+ (void)presentPowerActionSheetFrom:(UIViewController * _Nullable)presenter;

@end

NS_ASSUME_NONNULL_END
