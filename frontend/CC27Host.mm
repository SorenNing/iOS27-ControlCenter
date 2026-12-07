#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "CC27Preferences.h"
#import "CC27GlassSurface.h"
#import "CC27BackdropController.h"
#import "CC27SliderGlass.h"
#import "CC27LayoutEngine.h"
#include "../common/CC27Metrics.h"

static const void *kCC27TileGlassKey        = &kCC27TileGlassKey;
static const void *kCC27HeaderOverlayKey    = &kCC27HeaderOverlayKey;
static const void *kCC27PageRailKey         = &kCC27PageRailKey;
static const void *kCC27SecondaryOverlayKey = &kCC27SecondaryOverlayKey;
static const void *kCC27GallerySheetKey     = &kCC27GallerySheetKey;
static const void *kCC27EditingFlagKey      = &kCC27EditingFlagKey;
static const void *kCC27ActivePageKey       = &kCC27ActivePageKey;
static const void *kCC27NativeSuppressedKey = &kCC27NativeSuppressedKey;

// Original IMP slots (subclass-safe, once-protected)
static void (*gOrigContentLayout)(id, SEL) = nullptr;
static void (*gOrigContentTransitionExpanded)(id, SEL, BOOL) = nullptr;
static void (*gOrigOverlayViewDidLayout)(id, SEL) = nullptr;
static void (*gOrigOverlayViewWillAppear)(id, SEL, BOOL) = nullptr;
static void (*gOrigOverlayViewWillDisappear)(id, SEL, BOOL) = nullptr;

// Forward declarations (every static function declared before first use)
static BOOL CC27InstallHook(Class cls, SEL sel, IMP replacement, IMP *outOrig);
static UIView *CC27FindOverlayBackgroundView(UIViewController *vc);
static void CC27SetNativeForegroundHidden(UIViewController *vc, BOOL hidden);
static void CC27SwitchToPage(UIViewController *vc, NSUInteger targetIndex, BOOL animated);
static void CC27OpenGalleryOnVC(UIViewController *vc);
static void CC27ApplyTileGlass(UIView *containerView);
static void CC27HookContentLayout(id self, SEL _cmd);
static void CC27HookContentTransitionExpanded(id self, SEL _cmd, BOOL expanded);
static void CC27EnsureOverlayChrome(UIViewController *vc);
static void CC27HookOverlayViewDidLayout(id self, SEL _cmd);
static void CC27HookOverlayViewWillAppear(id self, SEL _cmd, BOOL animated);
static void CC27HookOverlayViewWillDisappear(id self, SEL _cmd, BOOL animated);
static void CC27InstallFrontendHooks(void);

static BOOL CC27InstallHook(Class cls, SEL sel, IMP replacement, IMP *outOrig) {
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

static UIView *CC27FindOverlayBackgroundView(UIViewController *vc) {
    if (!vc) return nil;
    @try {
        id bg = [vc valueForKey:@"overlayBackgroundView"];
        if ([bg isKindOfClass:UIView.class]) return (UIView *)bg;
    } @catch (__unused NSException *ex) {}
    @try {
        id bg = [vc valueForKey:@"_backgroundView"];
        if ([bg isKindOfClass:UIView.class]) return (UIView *)bg;
    } @catch (__unused NSException *ex) {}
    for (UIView *sub in vc.view.subviews) {
        NSString *clsName = NSStringFromClass(sub.class);
        if ([clsName containsString:@"OverlayBackground"] || [clsName containsString:@"MTMaterialView"]) {
            if (sub.bounds.size.width >= vc.view.bounds.size.width * 0.9 &&
                sub.bounds.size.height >= vc.view.bounds.size.height * 0.9) {
                return sub;
            }
        }
    }
    return nil;
}

// Cleanly hides ALL native Control Center module/scroll views when displaying Page 1/2/3,
// keeping only the full-screen sheer wallpaper background & our 27.3 chrome visible!
static void CC27SetNativeForegroundHidden(UIViewController *vc, BOOL hidden) {
    if (!vc || !vc.isViewLoaded) return;
    UIView *root = vc.view;
    UIView *bgView = CC27FindOverlayBackgroundView(vc);
    UIView *header = objc_getAssociatedObject(vc, kCC27HeaderOverlayKey);
    UIView *rail = objc_getAssociatedObject(vc, kCC27PageRailKey);
    UIView *secondary = objc_getAssociatedObject(vc, kCC27SecondaryOverlayKey);
    UIView *gallery = objc_getAssociatedObject(vc, kCC27GallerySheetKey);

    for (UIView *sub in root.subviews) {
        if (sub == bgView || sub == header || sub == rail || sub == secondary || sub == gallery) {
            continue;
        }
        NSString *clsName = NSStringFromClass(sub.class);
        // Keep status bar / header pocket visible so time & battery never disappear
        if ([clsName containsString:@"StatusBar"] || [clsName containsString:@"HeaderPocket"]) {
            continue;
        }
        NSNumber *wasSuppressed = objc_getAssociatedObject(sub, kCC27NativeSuppressedKey);
        if (hidden) {
            if (!wasSuppressed.boolValue) {
                objc_setAssociatedObject(sub, kCC27NativeSuppressedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            sub.hidden = YES;
            sub.alpha = 0.0;
            sub.userInteractionEnabled = NO;
        } else if (wasSuppressed.boolValue) {
            objc_setAssociatedObject(sub, kCC27NativeSuppressedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            sub.hidden = NO;
            sub.alpha = 1.0;
            sub.userInteractionEnabled = YES;
        }
    }
}

static void CC27SwitchToPage(UIViewController *vc, NSUInteger targetIndex, BOOL animated) {
    if (!vc || !vc.isViewLoaded) return;
    NSArray<CC27PageModel *> *pages = CC27LayoutStore.sharedStore.pages;
    if (pages.count == 0) return;
    if (targetIndex >= pages.count) targetIndex = pages.count - 1;

    objc_setAssociatedObject(vc, kCC27ActivePageKey, @(targetIndex), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CC27PageRailView *rail = objc_getAssociatedObject(vc, kCC27PageRailKey);
    CC27SecondaryPageOverlayView *sec = objc_getAssociatedObject(vc, kCC27SecondaryOverlayKey);
    CC27HeaderOverlayView *header = objc_getAssociatedObject(vc, kCC27HeaderOverlayKey);
    if (rail) rail.selectedPageIndex = targetIndex;

    if (targetIndex == 0) {
        // Restore Page 0 (Native CC modules in 27.3 Liquid Glass)
        CC27SetNativeForegroundHidden(vc, NO);
        if (sec) {
            if (animated) {
                [UIView animateWithDuration:kCC27ScrollResponse
                                      delay:0.0
                     usingSpringWithDamping:kCC27ScrollDamping
                      initialSpringVelocity:0.0
                                    options:UIViewAnimationOptionAllowUserInteraction
                                 animations:^{ sec.alpha = 0.0; }
                                 completion:^(__unused BOOL finished) { sec.hidden = YES; }];
            } else {
                sec.alpha = 0.0;
                sec.hidden = YES;
            }
        }
    } else if (sec) {
        // Hide ALL native Control Center modules so ZERO native overlap/bleed-through occurs!
        CC27SetNativeForegroundHidden(vc, YES);
        [sec displayPage:pages[targetIndex] pageIndex:targetIndex];
        sec.hidden = NO;
        [vc.view bringSubviewToFront:sec];
        if (header) [vc.view bringSubviewToFront:header];
        if (rail) [vc.view bringSubviewToFront:rail];
        if (animated) {
            sec.alpha = 0.0;
            [UIView animateWithDuration:kCC27ScrollResponse
                                  delay:0.0
                 usingSpringWithDamping:kCC27ScrollDamping
                  initialSpringVelocity:0.0
                                options:UIViewAnimationOptionAllowUserInteraction
                             animations:^{ sec.alpha = 1.0; }
                             completion:nil];
        } else {
            sec.alpha = 1.0;
        }
    }
}

static void CC27OpenGalleryOnVC(UIViewController *vc) {
    if (!vc || !vc.isViewLoaded) return;
    CC27GallerySheetView *old = objc_getAssociatedObject(vc, kCC27GallerySheetKey);
    if (old) [old removeFromSuperview];

    CC27GallerySheetView *sheet = [[CC27GallerySheetView alloc] initWithFrame:vc.view.bounds];
    __weak UIViewController *weakVC = vc;
    sheet.onSelectControl = ^(CC27ControlKind kind) {
        UIViewController *strongVC = weakVC;
        if (!strongVC) return;
        NSNumber *curNum = objc_getAssociatedObject(strongVC, kCC27ActivePageKey);
        NSUInteger targetPage = curNum ? curNum.unsignedIntegerValue : 2;
        NSArray<CC27PageModel *> *pages = CC27LayoutStore.sharedStore.pages;
        if (targetPage >= pages.count || pages[targetPage].pageKind != CC27PageKindGrid) {
            targetPage = 2; // Default to Connectivity grid page
        }
        [[CC27LayoutStore sharedStore] addControlKind:kind toPage:targetPage];
        CC27SwitchToPage(strongVC, targetPage, YES);
    };
    sheet.onDismiss = ^{
        UIViewController *strongVC = weakVC;
        if (strongVC) {
            objc_setAssociatedObject(strongVC, kCC27GallerySheetKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    };
    objc_setAssociatedObject(vc, kCC27GallerySheetKey, sheet, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [sheet presentAnimatedInView:vc.view];
}

static void CC27ApplyTileGlass(UIView *containerView) {
    if (!containerView || CGRectIsEmpty(containerView.bounds)) return;
    CC27SettingsSnapshot cfg = CC27CurrentSettings();
    BOOL active = cfg.enabled && cfg.glassEnabled;

    CC27GlassSurfaceView *glass = objc_getAssociatedObject(containerView, kCC27TileGlassKey);
    if (!active) {
        if (glass) {
            CC27SetNativeBackdropPaused(containerView, NO, glass);
            [glass removeFromSuperview];
            objc_setAssociatedObject(containerView, kCC27TileGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

    CGSize sz = containerView.bounds.size;
    CGFloat shortSide = MIN(sz.width, sz.height);
    CGFloat longSide = MAX(sz.width, sz.height);
    BOOL isCircleOrStrip = (shortSide <= 92.0) || (longSide >= shortSide * 1.45 && shortSide <= 110.0);
    CC27GlassShape shape = isCircleOrStrip ? CC27GlassShapeCapsule : CC27GlassShapeSquircle;

    if (!glass) {
        glass = [[CC27GlassSurfaceView alloc] initWithStyle:cfg.glassStyle shape:shape];
        [containerView insertSubview:glass atIndex:0];
        objc_setAssociatedObject(containerView, kCC27TileGlassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGFloat rad = isCircleOrStrip ? (shortSide * 0.5) : MIN(shortSide * 0.24, 34.0);
    [UIView performWithoutAnimation:^{
        if (!CGRectEqualToRect(glass.frame, containerView.bounds)) {
            glass.frame = containerView.bounds;
        }
        [glass applyCornerRadius:rad continuous:!isCircleOrStrip];
        [glass refreshAppearanceAndPerformance];
    }];

    CC27SetNativeBackdropPaused(containerView, glass.isUsingLiveBackboardGlass, glass);
}

static void CC27HookContentLayout(id self, SEL _cmd) {
    if (gOrigContentLayout) gOrigContentLayout(self, _cmd);
    if ([self isKindOfClass:UIView.class]) {
        CC27ApplyTileGlass((UIView *)self);
    }
}

static void CC27HookContentTransitionExpanded(id self, SEL _cmd, BOOL expanded) {
    if ([self isKindOfClass:UIView.class]) {
        CC27GlassSurfaceView *glass = objc_getAssociatedObject(self, kCC27TileGlassKey);
        if (glass) [glass prepareForExpansionOrDrag:expanded];
    }
    if (gOrigContentTransitionExpanded) gOrigContentTransitionExpanded(self, _cmd, expanded);
    if ([self isKindOfClass:UIView.class]) {
        CC27ApplyTileGlass((UIView *)self);
    }
}

static void CC27EnsureOverlayChrome(UIViewController *vc) {
    if (!vc || !vc.isViewLoaded || CGRectIsEmpty(vc.view.bounds)) return;
    CC27SettingsSnapshot cfg = CC27CurrentSettings();
    UIView *root = vc.view;

    UIView *bgView = CC27FindOverlayBackgroundView(vc);
    if (bgView) {
        CC27RefreshOverlayBackdropView(bgView);
    }

    CC27HeaderOverlayView *header = objc_getAssociatedObject(vc, kCC27HeaderOverlayKey);
    CC27PageRailView *rail = objc_getAssociatedObject(vc, kCC27PageRailKey);
    CC27SecondaryPageOverlayView *secondary = objc_getAssociatedObject(vc, kCC27SecondaryOverlayKey);

    if (!cfg.enabled) {
        CC27SetNativeForegroundHidden(vc, NO);
        [header removeFromSuperview];
        [rail removeFromSuperview];
        [secondary removeFromSuperview];
        objc_setAssociatedObject(vc, kCC27HeaderOverlayKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(vc, kCC27PageRailKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(vc, kCC27SecondaryOverlayKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    UIEdgeInsets safe = root.safeAreaInsets;
    // Measured directly from iPhone 15/16 Pro Max dual-SIM Control Center (status bar ends at ~132pt,
    // first module row starts at ~172pt). Place '+' and Power cleanly inside the open gap [133..167pt].
    CGFloat topY = MAX(safe.top + 74.0, 133.0);

    if (cfg.headerControlsEnabled) {
        if (!header) {
            header = [[CC27HeaderOverlayView alloc] initWithFrame:CGRectZero];
            __weak UIViewController *weakVC = vc;
            header.onTapAddButton = ^{
                UIViewController *strongVC = weakVC;
                if (!strongVC) return;
                NSNumber *edNum = objc_getAssociatedObject(strongVC, kCC27EditingFlagKey);
                BOOL nextEdit = !edNum.boolValue;
                objc_setAssociatedObject(strongVC, kCC27EditingFlagKey, @(nextEdit), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                CC27HeaderOverlayView *h = objc_getAssociatedObject(strongVC, kCC27HeaderOverlayKey);
                CC27SecondaryPageOverlayView *sec = objc_getAssociatedObject(strongVC, kCC27SecondaryOverlayKey);
                h.editing = nextEdit;
                sec.editing = nextEdit;
                if (nextEdit) {
                    NSNumber *curPage = objc_getAssociatedObject(strongVC, kCC27ActivePageKey);
                    NSUInteger idx = curPage ? curPage.unsignedIntegerValue : 0;
                    if (idx == 0 || idx == 1) {
                        // Jump to editable Connectivity grid page when entering edit mode from Favorites/Media
                        CC27SwitchToPage(strongVC, 2, YES);
                    }
                }
            };
            header.onTriggerPowerButton = ^{
                [CC27ControlActions presentPowerActionSheetFrom:weakVC];
            };
            [root addSubview:header];
            objc_setAssociatedObject(vc, kCC27HeaderOverlayKey, header, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        header.hidden = NO;
        header.frame = CGRectMake(0.0, topY, root.bounds.size.width, 38.0);
        [root bringSubviewToFront:header];
        [header refreshGlass];
    } else if (header) {
        header.hidden = YES;
    }

    if (cfg.multiPageEnabled) {
        if (!secondary) {
            secondary = [[CC27SecondaryPageOverlayView alloc] initWithFrame:CGRectZero];
            secondary.presenter = vc;
            secondary.hidden = YES;
            __weak UIViewController *weakVC = vc;
            secondary.onRequestOpenGallery = ^{
                CC27OpenGalleryOnVC(weakVC);
            };
            secondary.onRequestPageStep = ^(NSInteger delta) {
                UIViewController *strongVC = weakVC;
                if (!strongVC) return;
                NSNumber *cur = objc_getAssociatedObject(strongVC, kCC27ActivePageKey);
                NSInteger curIdx = cur ? cur.integerValue : 0;
                NSInteger count = (NSInteger)CC27LayoutStore.sharedStore.pages.count;
                NSInteger nextIdx = curIdx + delta;
                if (nextIdx < 0) nextIdx = 0;
                if (nextIdx >= count) nextIdx = count - 1;
                if (nextIdx != curIdx) {
                    CC27SwitchToPage(strongVC, (NSUInteger)nextIdx, YES);
                }
            };
            [root addSubview:secondary];
            objc_setAssociatedObject(vc, kCC27SecondaryOverlayKey, secondary, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        secondary.frame = CGRectMake(0.0, topY + 46.0, root.bounds.size.width, root.bounds.size.height - (topY + 60.0));

        if (!rail) {
            rail = [[CC27PageRailView alloc] initWithFrame:CGRectZero];
            [rail configureWithPages:CC27LayoutStore.sharedStore.pages];
            __weak UIViewController *weakVC = vc;
            rail.onSelectPage = ^(NSUInteger idx) {
                CC27SwitchToPage(weakVC, idx, YES);
            };
            [root addSubview:rail];
            objc_setAssociatedObject(vc, kCC27PageRailKey, rail, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        rail.hidden = NO;
        CGFloat railH = 28.0 * MAX(CC27LayoutStore.sharedStore.pages.count, (NSUInteger)4) + 16.0;
        rail.frame = CGRectMake(root.bounds.size.width - 32.0, (root.bounds.size.height - railH) * 0.5, 26.0, railH);
        [root bringSubviewToFront:rail];
        [rail refreshGlass];

        // Keep native foreground suppressed if currently viewing a secondary page across re-layouts
        NSNumber *curPage = objc_getAssociatedObject(vc, kCC27ActivePageKey);
        if (curPage && curPage.unsignedIntegerValue > 0) {
            CC27SetNativeForegroundHidden(vc, YES);
        }
    } else {
        CC27SetNativeForegroundHidden(vc, NO);
        if (rail) rail.hidden = YES;
        if (secondary) secondary.hidden = YES;
    }
}

static void CC27HookOverlayViewDidLayout(id self, SEL _cmd) {
    if (gOrigOverlayViewDidLayout) gOrigOverlayViewDidLayout(self, _cmd);
    if ([self isKindOfClass:UIViewController.class]) {
        CC27EnsureOverlayChrome((UIViewController *)self);
    }
}

static void CC27HookOverlayViewWillAppear(id self, SEL _cmd, BOOL animated) {
    if (gOrigOverlayViewWillAppear) gOrigOverlayViewWillAppear(self, _cmd, animated);
    if ([self isKindOfClass:UIViewController.class]) {
        CC27EnsureOverlayChrome((UIViewController *)self);
    }
}

static void CC27HookOverlayViewWillDisappear(id self, SEL _cmd, BOOL animated) {
    if ([self isKindOfClass:UIViewController.class]) {
        UIViewController *vc = (UIViewController *)self;
        objc_setAssociatedObject(vc, kCC27EditingFlagKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CC27HeaderOverlayView *h = objc_getAssociatedObject(vc, kCC27HeaderOverlayKey);
        CC27SecondaryPageOverlayView *sec = objc_getAssociatedObject(vc, kCC27SecondaryOverlayKey);
        CC27GallerySheetView *sheet = objc_getAssociatedObject(vc, kCC27GallerySheetKey);
        if (h) h.editing = NO;
        if (sec) sec.editing = NO;
        if (sheet) {
            [sheet removeFromSuperview];
            objc_setAssociatedObject(vc, kCC27GallerySheetKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        // Always reset cleanly back to Page 0 & restore native views when Control Center closes
        CC27SwitchToPage(vc, 0, NO);
    }
    if (gOrigOverlayViewWillDisappear) gOrigOverlayViewWillDisappear(self, _cmd, animated);
}

static void CC27InstallFrontendHooks(void) {
    static BOOL gDoneHost = NO;
    if (gDoneHost) return;
    gDoneHost = YES;

    CC27PreferencesBootstrap();
    CC27InstallBackdropHooks();
    CC27InstallSliderGlassHooks();

    // 1. Module content platter container (27.3 Liquid Glass, independent per-tile backdrop)
    Class containerCls = NSClassFromString(@"CCUIContentModuleContentContainerView");
    if (containerCls) {
        CC27InstallHook(containerCls, @selector(layoutSubviews),
                        (IMP)CC27HookContentLayout, (IMP *)&gOrigContentLayout);
        CC27InstallHook(containerCls, NSSelectorFromString(@"transitionToExpandedMode:"),
                        (IMP)CC27HookContentTransitionExpanded, (IMP *)&gOrigContentTransitionExpanded);
    }

    // 2. Control Center overlay view controller (+/Power header, multi-page rail, clean native hide/restore)
    Class overlayCls = NSClassFromString(@"CCUIModularControlCenterOverlayViewController");
    if (overlayCls) {
        CC27InstallHook(overlayCls, @selector(viewDidLayoutSubviews),
                        (IMP)CC27HookOverlayViewDidLayout, (IMP *)&gOrigOverlayViewDidLayout);
        CC27InstallHook(overlayCls, @selector(viewWillAppear:),
                        (IMP)CC27HookOverlayViewWillAppear, (IMP *)&gOrigOverlayViewWillAppear);
        CC27InstallHook(overlayCls, @selector(viewWillDisappear:),
                        (IMP)CC27HookOverlayViewWillDisappear, (IMP *)&gOrigOverlayViewWillDisappear);
    }
}

__attribute__((constructor))
static void CC27SpringBoardEntry(void) {
    @autoreleasepool {
        NSString *proc = NSProcessInfo.processInfo.processName;
        if (![proc isEqualToString:@"SpringBoard"]) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            CC27InstallFrontendHooks();
        });
    }
}
