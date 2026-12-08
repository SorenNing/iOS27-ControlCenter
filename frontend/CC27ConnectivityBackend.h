#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct CC27ConnectivityState {
    BOOL active;
    BOOL available;
    BOOL transitional;
} CC27ConnectivityState;

@interface CC27ConnectivitySnapshot : NSObject
@property (nonatomic, assign) BOOL active;
@property (nonatomic, assign) BOOL available;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, strong) UIColor *activeColor;
@end

// Real iOS 17.2.1 wireless state & action engine for iOS 27.3 standalone connectivity tiles:
// Airplane, AirDrop, Wi-Fi, Cellular Data, Bluetooth, Personal Hotspot, VPN.
@interface CC27ConnectivityBackend : NSObject

+ (instancetype)sharedBackend;

- (CC27ConnectivitySnapshot *)snapshotForModuleId:(NSString *)moduleId;
- (void)toggleModuleId:(NSString *)moduleId completion:(nullable void (^)(void))completion;
- (void)presentExpandedMenuForModuleId:(NSString *)moduleId
                        fromController:(nullable UIViewController *)presenter
                            completion:(nullable void (^)(void))completion;

@end

NS_ASSUME_NONNULL_END
