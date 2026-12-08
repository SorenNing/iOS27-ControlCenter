#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "CC27Preferences.h"
#import "CC27ModuleHost.h"
#import "CC27ShellViewController.h"

static const void *kCC27ShellControllerKey = &kCC27ShellControllerKey;
static const void *kCC27SuppressedNativeScrollKey = &kCC27SuppressedNativeScrollKey;

// Original IMP slots (once-protected, subclass-safe)
static void (*gOrigOverlayViewDidLoad)(id, SEL) = nullptr;
static void (*gOrigOverlayViewWillAppear)(id, SEL, BOOL) = nullptr;
static void (*gOrigOverlayViewDidLayout)(id, SEL) = nullptr;
static void (*gOrigOverlayViewWillDisappear)(id, SEL, BOOL) = nullptr;
static void (*gOrigOverlayBeginPresentation)(id, SEL, BOOL, BOOL) = nullptr;

static void (*gOrigCollectionPopulate)(id, SEL) = nullptr;
static void (*gOrigCollectionViewDidLayout)(id, SEL) = nullptr;
static CGRect (*gOrigCollectionCompactFrame)(id, SEL, id) = nullptr;
static CGRect (*gOrigCollectionCompactBgFrame)(id, SEL, id) = nullptr;
static void (*gOrigCollectionWillOpenExpanded)(id, SEL, id, id) = nullptr;
static void (*gOrigCollectionDidCloseExpanded)(id, SEL, id, id) = nullptr;

// Forward declarations (every static function declared before first use)
static BOOL CC27HookInstanceMethod(Class cls, SEL sel, IMP replacement, IMP *outOrig);
static UIView * _Nullable CC27FindHeaderPocketView(UIViewController *overlayVC);
static UIView * _Nullable CC27FindNativeCollectionScrollView(UIViewController *overlayVC);
static CGFloat CC27MeasureHeaderBottomY(UIViewController *overlayVC);
static void CC27MountOrSyncShellOnOverlay(UIViewController *overlayVC);
static void CC27HookOverlayViewDidLoad(id self, SEL _cmd);
static void CC27HookOverlayViewWillAppear(id self, SEL _cmd, BOOL animated);
static void CC27HookOverlayViewDidLayout(id self, SEL _cmd);
static void CC27HookOverlayViewWillDisappear(id self, SEL _cmd, BOOL animated);
static void CC27HookOverlayBeginPresentation(id self, SEL _cmd, BOOL animated, BOOL interactive);
static void CC27HookCollectionPopulate(id self, SEL _cmd);
static void CC27HookCollectionViewDidLayout(id self, SEL _cmd);
static CGRect CC27HookCollectionCompactFrame(id self, SEL _cmd, id containerVC);
static CGRect CC27HookCollectionCompactBgFrame(id self, SEL _cmd, id containerVC);
static void CC27HookCollectionWillOpenExpanded(id self, SEL _cmd, id containerVC, id module);
static void CC27HookCollectionDidCloseExpanded(id self, SEL _cmd, id containerVC, id module);
static void CC27InstallHooksOnce(void);

static BOOL CC27HookInstanceMethod(Class cls, SEL sel, IMP replacement, IMP *outOrig) {
    if (!cls || !sel || !replacement || !outOrig) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    IMP orig = method_getImplementation(m);
    if (orig == replacement) return NO;
    *outOrig = orig;
    if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(m))) {
        method_setImplementation(m, replacement);
    }
    return YES;
}

static UIView *CC27FindHeaderPocketView(UIViewController *overlayVC) {
    if (!overlayVC || !overlayVC.isViewLoaded) return nil;
    SEL headerSel = NSSelectorFromString(@"overlayHeaderView");
    if ([overlayVC respondsToSelector:headerSel]) {
        id v = ((id (*)(id, SEL))objc_msgSend)(overlayVC, headerSel);
        if ([v isKindOfClass:UIView.class]) return (UIView *)v;
    }
    @try {
        id v = [overlayVC valueForKey:@"_headerPocketView"];
        if ([v isKindOfClass:UIView.class]) return (UIView *)v;
    } @catch (__unused NSException *ex) {}
    return nil;
}

static UIView *CC27FindNativeCollectionScrollView(UIViewController *overlayVC) {
    if (!overlayVC) return nil;
    SEL scrollSel = NSSelectorFromString(@"overlayScrollView");
    if ([overlayVC respondsToSelector:scrollSel]) {
        id sv = ((id (*)(id, SEL))objc_msgSend)(overlayVC, scrollSel);
        if ([sv isKindOfClass:UIView.class] && sv != overlayVC.view) return (UIView *)sv;
    }
    @try {
        id sv = [overlayVC valueForKey:@"_scrollView"];
        if ([sv isKindOfClass:UIView.class] && sv != overlayVC.view) return (UIView *)sv;
    } @catch (__unused NSException *ex) {}
    UIViewController *colVC = [CC27ModuleHost.sharedHost collectionController];
    if (colVC && colVC.isViewLoaded && colVC.view != overlayVC.view) {
        return colVC.view;
    }
    return nil;
}

static CGFloat CC27MeasureHeaderBottomY(UIViewController *overlayVC) {
    if (!overlayVC || !overlayVC.isViewLoaded) return 136.0;
    UIView *root = overlayVC.view;
    CGFloat safeTop = root.safeAreaInsets.top;
    // Dual-SIM status bar on Dynamic Island iPhones extends down to ~130pt
    CGFloat best = MAX(safeTop + 76.0, 136.0);
    UIView *hpView = CC27FindHeaderPocketView(overlayVC);
    if (hpView && !hpView.hidden && hpView.bounds.size.height > 10.0) {
        CGRect converted = [hpView convertRect:hpView.bounds toView:root];
        CGFloat bottom = CGRectGetMaxY(converted);
        if (bottom >= 96.0 && bottom <= 176.0) {
            best = MAX(best, bottom + 4.0);
        }
    }
    return best;
}

static void CC27MountOrSyncShellOnOverlay(UIViewController *overlayVC) {
    if (!overlayVC || !overlayVC.isViewLoaded) return;
    [CC27ModuleHost.sharedHost attachOverlayController:overlayVC];

    CC27UserConfig cfg = [CC27Preferences.sharedPreferences currentConfig];
    CC27ShellViewController *shell = objc_getAssociatedObject(overlayVC, kCC27ShellControllerKey);
    UIView *nativeScroll = CC27FindNativeCollectionScrollView(overlayVC);
    // CRITICAL: Always mount directly on overlayVC.view — NEVER inside _containerView!
    // On iOS 17 CCUIModularControlCenterOverlayViewController, _containerView is a subview of _scrollView,
    // so hiding _scrollView hid everything mounted inside _containerView (blank screen bug in 1.0.1).
    UIView *hostRoot = overlayVC.view;
    if (!hostRoot) return;

    if (!cfg.enabled) {
        if (shell) {
            [CC27ModuleHost.sharedHost returnAllAdoptedModulesToCollection];
            [shell willMoveToParentViewController:nil];
            [shell.view removeFromSuperview];
            [shell removeFromParentViewController];
            objc_setAssociatedObject(overlayVC, kCC27ShellControllerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (nativeScroll && [objc_getAssociatedObject(nativeScroll, kCC27SuppressedNativeScrollKey) boolValue]) {
            nativeScroll.hidden = NO;
            nativeScroll.alpha = 1.0;
            nativeScroll.userInteractionEnabled = YES;
            objc_setAssociatedObject(nativeScroll, kCC27SuppressedNativeScrollKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

    if (!shell) {
        shell = [[CC27ShellViewController alloc] init];
        shell.overlayViewController = overlayVC;
        [overlayVC addChildViewController:shell];
        shell.view.frame = hostRoot.bounds;
        shell.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [hostRoot addSubview:shell.view];
        [shell didMoveToParentViewController:overlayVC];
        objc_setAssociatedObject(overlayVC, kCC27ShellControllerKey, shell, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [shell refreshAllPagesAndModules];
    } else if (shell.view.superview != hostRoot) {
        [shell.view removeFromSuperview];
        shell.view.frame = hostRoot.bounds;
        [hostRoot addSubview:shell.view];
    }

    // Hide iOS 17 native single-page scroll view ONLY when it is strictly NOT an ancestor of shell.view
    if (nativeScroll && nativeScroll != hostRoot && ![shell.view isDescendantOfView:nativeScroll]) {
        objc_setAssociatedObject(nativeScroll, kCC27SuppressedNativeScrollKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        nativeScroll.hidden = YES;
        nativeScroll.alpha = 0.0;
        nativeScroll.userInteractionEnabled = NO;
    }

    shell.headerSafeTopY = CC27MeasureHeaderBottomY(overlayVC);
    shell.view.frame = hostRoot.bounds;
    shell.view.hidden = NO;
    shell.view.alpha = 1.0;
    shell.view.userInteractionEnabled = YES;

    // Keep shell cleanly above _backgroundView & hidden _scrollView, and below _headerPocketView
    UIView *hpView = CC27FindHeaderPocketView(overlayVC);
    if (hpView && hpView.superview == hostRoot) {
        [hostRoot insertSubview:shell.view belowSubview:hpView];
    } else {
        [hostRoot bringSubviewToFront:shell.view];
    }
}

static void CC27HookOverlayViewDidLoad(id self, SEL _cmd) {
    if (gOrigOverlayViewDidLoad) gOrigOverlayViewDidLoad(self, _cmd);
    if ([self isKindOfClass:UIViewController.class]) {
        CC27MountOrSyncShellOnOverlay((UIViewController *)self);
    }
}

static void CC27HookOverlayViewWillAppear(id self, SEL _cmd, BOOL animated) {
    if (gOrigOverlayViewWillAppear) gOrigOverlayViewWillAppear(self, _cmd, animated);
    if ([self isKindOfClass:UIViewController.class]) {
        UIViewController *ovc = (UIViewController *)self;
        CC27MountOrSyncShellOnOverlay(ovc);
        CC27ShellViewController *shell = objc_getAssociatedObject(ovc, kCC27ShellControllerKey);
        [shell prepareForControlCenterAppear];
    }
}

static void CC27HookOverlayViewDidLayout(id self, SEL _cmd) {
    if (gOrigOverlayViewDidLayout) gOrigOverlayViewDidLayout(self, _cmd);
    if ([self isKindOfClass:UIViewController.class]) {
        CC27MountOrSyncShellOnOverlay((UIViewController *)self);
    }
}

static void CC27HookOverlayViewWillDisappear(id self, SEL _cmd, BOOL animated) {
    if (gOrigOverlayViewWillDisappear) gOrigOverlayViewWillDisappear(self, _cmd, animated);
    if ([self isKindOfClass:UIViewController.class]) {
        CC27ShellViewController *shell = objc_getAssociatedObject(self, kCC27ShellControllerKey);
        [shell prepareForControlCenterDisappear];
    }
}

static void CC27HookOverlayBeginPresentation(id self, SEL _cmd, BOOL animated, BOOL interactive) {
    if (gOrigOverlayBeginPresentation) gOrigOverlayBeginPresentation(self, _cmd, animated, interactive);
    if ([self isKindOfClass:UIViewController.class]) {
        UIViewController *ovc = (UIViewController *)self;
        CC27MountOrSyncShellOnOverlay(ovc);
        CC27ShellViewController *shell = objc_getAssociatedObject(ovc, kCC27ShellControllerKey);
        [shell prepareForControlCenterAppear];
    }
}

static void CC27HookCollectionPopulate(id self, SEL _cmd) {
    if ([self isKindOfClass:UIViewController.class]) {
        [CC27ModuleHost.sharedHost attachCollectionController:(UIViewController *)self];
    }
    // Return adopted VCs to CCUIModuleCollectionViewController before native repopulation
    // so Apple's internal addChildViewController:/addSubview: never hits UIViewControllerHierarchyInconsistency.
    [CC27ModuleHost.sharedHost returnAllAdoptedModulesToCollection];
    if (gOrigCollectionPopulate) gOrigCollectionPopulate(self, _cmd);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (CC27ModuleHost.sharedHost.onSystemModulesReloaded) {
            CC27ModuleHost.sharedHost.onSystemModulesReloaded();
        }
    });
}

static void CC27HookCollectionViewDidLayout(id self, SEL _cmd) {
    if (gOrigCollectionViewDidLayout) gOrigCollectionViewDidLayout(self, _cmd);
    if ([CC27Preferences.sharedPreferences currentConfig].enabled) {
        [CC27ModuleHost.sharedHost syncAllAdoptedModuleFrames];
    }
}

static CGRect CC27HookCollectionCompactFrame(id self, SEL _cmd, id containerVC) {
    if ([CC27Preferences.sharedPreferences currentConfig].enabled &&
        [self isKindOfClass:UIViewController.class] &&
        [containerVC isKindOfClass:UIViewController.class]) {
        CGRect resolved = CGRectZero;
        if ([CC27ModuleHost.sharedHost resolveCompactFrameForContainerVC:(UIViewController *)containerVC
                                                                  inView:((UIViewController *)self).view
                                                                 outRect:&resolved]) {
            return resolved;
        }
    }
    return gOrigCollectionCompactFrame ? gOrigCollectionCompactFrame(self, _cmd, containerVC) : CGRectZero;
}

static CGRect CC27HookCollectionCompactBgFrame(id self, SEL _cmd, id containerVC) {
    if ([CC27Preferences.sharedPreferences currentConfig].enabled &&
        [self isKindOfClass:UIViewController.class] &&
        [containerVC isKindOfClass:UIViewController.class]) {
        CGRect resolved = CGRectZero;
        if ([CC27ModuleHost.sharedHost resolveCompactFrameForContainerVC:(UIViewController *)containerVC
                                                                  inView:((UIViewController *)self).view
                                                                 outRect:&resolved]) {
            return resolved;
        }
    }
    return gOrigCollectionCompactBgFrame ? gOrigCollectionCompactBgFrame(self, _cmd, containerVC) : CGRectZero;
}

static void CC27HookCollectionWillOpenExpanded(id self, SEL _cmd, id containerVC, id module) {
    if (gOrigCollectionWillOpenExpanded) gOrigCollectionWillOpenExpanded(self, _cmd, containerVC, module);
    if (CC27ModuleHost.sharedHost.onModuleExpandedStateChanged) {
        CC27ModuleHost.sharedHost.onModuleExpandedStateChanged(YES);
    }
}

static void CC27HookCollectionDidCloseExpanded(id self, SEL _cmd, id containerVC, id module) {
    if (gOrigCollectionDidCloseExpanded) gOrigCollectionDidCloseExpanded(self, _cmd, containerVC, module);
    if (CC27ModuleHost.sharedHost.onModuleExpandedStateChanged) {
        CC27ModuleHost.sharedHost.onModuleExpandedStateChanged(NO);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [CC27ModuleHost.sharedHost syncAllAdoptedModuleFrames];
    });
}

static void CC27InstallHooksOnce(void) {
    static BOOL gDoneOverlay = NO;
    Class overlayCls = NSClassFromString(@"CCUIModularControlCenterOverlayViewController");
    if (overlayCls && !gDoneOverlay) {
        gDoneOverlay = YES;
        CC27HookInstanceMethod(overlayCls, @selector(viewDidLoad), (IMP)CC27HookOverlayViewDidLoad, (IMP *)&gOrigOverlayViewDidLoad);
        CC27HookInstanceMethod(overlayCls, @selector(viewWillAppear:), (IMP)CC27HookOverlayViewWillAppear, (IMP *)&gOrigOverlayViewWillAppear);
        CC27HookInstanceMethod(overlayCls, @selector(viewDidLayoutSubviews), (IMP)CC27HookOverlayViewDidLayout, (IMP *)&gOrigOverlayViewDidLayout);
        CC27HookInstanceMethod(overlayCls, @selector(viewWillDisappear:), (IMP)CC27HookOverlayViewWillDisappear, (IMP *)&gOrigOverlayViewWillDisappear);
        CC27HookInstanceMethod(overlayCls, NSSelectorFromString(@"_beginPresentationAnimated:interactive:"), (IMP)CC27HookOverlayBeginPresentation, (IMP *)&gOrigOverlayBeginPresentation);
    }

    static BOOL gDoneCollection = NO;
    Class colCls = NSClassFromString(@"CCUIModuleCollectionViewController");
    if (colCls && !gDoneCollection) {
        gDoneCollection = YES;
        CC27HookInstanceMethod(colCls, NSSelectorFromString(@"_populateModuleViewControllers"), (IMP)CC27HookCollectionPopulate, (IMP *)&gOrigCollectionPopulate);
        CC27HookInstanceMethod(colCls, @selector(viewDidLayoutSubviews), (IMP)CC27HookCollectionViewDidLayout, (IMP *)&gOrigCollectionViewDidLayout);
        CC27HookInstanceMethod(colCls, NSSelectorFromString(@"compactModeFrameForContentModuleContainerViewController:"), (IMP)CC27HookCollectionCompactFrame, (IMP *)&gOrigCollectionCompactFrame);
        CC27HookInstanceMethod(colCls, NSSelectorFromString(@"compactBackgroundFrameForContentModuleContainerViewController:"), (IMP)CC27HookCollectionCompactBgFrame, (IMP *)&gOrigCollectionCompactBgFrame);
        CC27HookInstanceMethod(colCls, NSSelectorFromString(@"contentModuleContainerViewController:willOpenExpandedModule:"), (IMP)CC27HookCollectionWillOpenExpanded, (IMP *)&gOrigCollectionWillOpenExpanded);
        CC27HookInstanceMethod(colCls, NSSelectorFromString(@"contentModuleContainerViewController:didCloseExpandedModule:"), (IMP)CC27HookCollectionDidCloseExpanded, (IMP *)&gOrigCollectionDidCloseExpanded);
    }
}

__attribute__((constructor))
static void CC27SpringBoardEntry(void) {
    @autoreleasepool {
        [CC27Preferences sharedPreferences];
        CC27InstallHooksOnce();
        // Safe bounded retry in case ControlCenterUI loads slightly after SpringBoard constructor
        for (int i = 1; i <= 5; ++i) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * 1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                CC27InstallHooksOnce();
            });
        }
    }
}
