#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct CC27UserConfig {
    BOOL enabled;
    BOOL longPressBlankToEdit;
    BOOL showHeaderControls;
    BOOL showPageRail;
    BOOL enableVelocityStretch;
} CC27UserConfig;

@interface CC27Preferences : NSObject

+ (instancetype)sharedPreferences;

- (CC27UserConfig)currentConfig;
- (void)reload;
- (void)setBoolValue:(BOOL)value forKey:(NSString *)key;
- (void)postResetLayoutNotification;

@end

NS_ASSUME_NONNULL_END
