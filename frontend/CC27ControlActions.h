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
    CC27ControlKindLockScreen,
    CC27ControlKindCamera,
    CC27ControlKindCalculator,
    CC27ControlKindTimer,
    CC27ControlKindSettings,
    CC27ControlKindCount
};

typedef NS_ENUM(NSInteger, CC27MediaCommand) {
    CC27MediaCommandTogglePlayPause = 2,
    CC27MediaCommandNextTrack = 4,
    CC27MediaCommandPreviousTrack = 5,
};

@interface CC27NowPlayingInfo : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, strong, nullable) UIImage *artwork;
@property (nonatomic, assign) BOOL playing;
@end

@interface CC27ControlActions : NSObject

+ (NSString *)displayTitleForKind:(CC27ControlKind)kind;
+ (NSString *)statusSubtitleForKind:(CC27ControlKind)kind active:(BOOL)active;
+ (UIImage *)glyphImageForKind:(CC27ControlKind)kind active:(BOOL)active pointSize:(CGFloat)pt;
+ (UIColor *)activeTintForKind:(CC27ControlKind)kind;
+ (BOOL)isControlActive:(CC27ControlKind)kind;
+ (void)toggleControl:(CC27ControlKind)kind fromPresenter:(UIViewController * _Nullable)presenter;
+ (void)presentPowerActionSheetFrom:(UIViewController * _Nullable)presenter;

// Real MediaRemote integration (zero private framework hard link)
+ (void)fetchNowPlayingWithCompletion:(void (^)(CC27NowPlayingInfo *info))completion;
+ (void)sendMediaCommand:(CC27MediaCommand)command;

@end

NS_ASSUME_NONNULL_END
