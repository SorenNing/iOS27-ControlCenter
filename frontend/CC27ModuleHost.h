#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Bridges our 27.3 Shell with iOS 17.2.1's live CCUIModuleCollectionViewController & CCUIModuleInstanceManager,
// adopting REAL CCUIContentModuleContainerViewController instances so every Apple & 3rd-party CC module
// renders with authentic icons, .ca animations, sliders, and native long-press expanded presentations.
@interface CC27ModuleHost : NSObject

+ (instancetype)sharedHost;

- (void)attachOverlayController:(UIViewController *)overlayVC;
- (void)attachCollectionController:(UIViewController *)collectionVC;
- (nullable UIViewController *)overlayController;
- (nullable UIViewController *)collectionController;

// Returns the real CCUIContentModuleContainerViewController for moduleId if loaded
- (nullable UIViewController *)containerViewControllerForModuleId:(NSString *)moduleId;

// Returns the real container view (CCUIContentModuleContainerView or containerVC.view) to embed inside a tile
- (nullable UIView *)adoptModuleViewForModuleId:(NSString *)moduleId
                                       ownerTag:(NSString *)tileUid
                                     targetHost:(UIView *)hostView;

// Releases an adopted module view when its tile is deleted or torn down
- (void)releaseModuleViewForModuleId:(NSString *)moduleId ownerTag:(NSString *)tileUid;

// Cleanly returns all adopted CCUIContentModuleContainerViewControllers back to CCUIModuleCollectionViewController
// (called before native _populateModuleViewControllers or when disabling tweak to prevent UIKit hierarchy mismatch)
- (void)returnAllAdoptedModulesToCollection;

// Keeps adopted module views pinned to their host tile bounds after native layout/dismissal passes
- (void)syncAllAdoptedModuleFrames;

// Ensures a module from CCSModuleRepository is enabled & instantiated by iOS's CCUIModuleInstanceManager
- (void)ensureSystemModuleLoaded:(NSString *)moduleId;

// Coordinate bridge: returns the adopted tile's live rect converted into targetView for native expansion zoom
- (BOOL)resolveCompactFrameForContainerVC:(UIViewController *)containerVC
                                   inView:(UIView *)targetView
                                  outRect:(CGRect *)outRect;

// Notifies our host when a native module expands/collapses so chrome hides cleanly
@property (nonatomic, copy, nullable) void (^onModuleExpandedStateChanged)(BOOL expanded);
@property (nonatomic, copy, nullable) void (^onSystemModulesReloaded)(void);

// Utility actions (native power down, lock screen, respring, launch app)
+ (void)triggerNativePowerDownFrom:(nullable UIViewController *)presenter;
+ (void)lockDeviceNow;
+ (void)respringSpringBoard;
+ (void)openAppWithBundleId:(NSString *)bundleId;

@end

NS_ASSUME_NONNULL_END
