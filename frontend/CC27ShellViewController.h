#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Complete iOS 27.3 Multi-Page Control Center Shell (Zero Glass, 100% Native Material & Real Modules)
// Takes over ALL pages including Page 0 (❤️ Favorites), Page 1 (🎵 Media), Page 2 (📡 Connectivity),
// plus custom pages and automatic trailing blank page during edit mode.
@interface CC27ShellViewController : UIViewController

@property (nonatomic, weak, nullable) UIViewController *overlayViewController;
@property (nonatomic, assign, getter=isEditingMode) BOOL editingMode;
@property (nonatomic, assign) CGFloat headerSafeTopY;

- (void)refreshAllPagesAndModules;
- (void)syncPreferencesAndChrome;
- (void)prepareForControlCenterAppear;
- (void)prepareForControlCenterDisappear;
- (void)handleNativeModuleExpanded:(BOOL)expanded;
- (void)resetToDefaultLayout;

@end

NS_ASSUME_NONNULL_END
