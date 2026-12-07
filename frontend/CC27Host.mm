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
static const void *kCC27RoundBtnGlassKey    = &kCC27RoundBtnGlassKey;
static const void *kCC27HeaderOverlayKey    = &kCC27HeaderOverlayKey;
static const void *kCC27PageRailKey         = &kCC27PageRailKey;
static const void *kCC27SecondaryOverlayKey = &kCC27SecondaryOverlayKey;
static const void *kCC27EditingFlagKey      = &kCC27EditingFlagKey;

// Original IMP slots (subclass-safe, once-protected)
static void (*gOrigContentLayout)(id, SEL) = nullptr;
static void (*gOrigContentTransitionExpanded)(id, SEL, BOOL) = nullptr;
static void (*gOrigRoundButtonLayout)(id, SEL) = nullptr;
static void (*gOrigOverlayViewDidLayout)(id, SEL) = nullptr;
static void (*gOrigOverlayViewWillAppear)(id, SEL, BOOL) = nullptr;

// Forward declarations (every static function declared before first use)
static BOOL CC27InstallHook(Class cls, SEL sel, IMP replacement, IMP *outOrig);
static void CC27ApplyTileGlass(UIView *containerView);
static void CC27HookContentLayout(id self, SEL _cmd);
static void CC27HookContentTransitionExpanded(id self, SEL _cmd, BOOL expanded);
static void CC27ApplyRoundButtonGlass(UIView *btn);
static void CC27HookRoundButtonLayout(id self, SEL _cmd);
static void CC27EnsureOverlayChrome(UIViewController *vc);
static void CC27HookOverlayViewDidLayout(id self, SEL _cmd);
static void CC27HookOverlayViewWillAppear(id self, SEL _cmd, BOOL animated);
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
        glass.backdropGroupName = kCC27GridSharedBackdropGroupName;
        [containerView insertSubview:glass atIndex:0];
        objc_setAssociatedObject(containerView, kCC27TileGlassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGFloat rad = isCircleOrStrip ? (shortSide * 0.5) : MIN(shortSide * 0.24, 34.0);
    [UIView performWithoutAnimation:^{
        glass.frame = containerView.bounds;
        [glass applyCornerRadius:rad continuous:!isCircleOrStrip];
        [glass refreshAppearanceAndPerformance];
    }];

    // Reversibly pause occluded native MTMaterialView blur layers to save ~25 GPU passes/frame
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
        if (glass) {
            // Detach shared backdrop group before expansion so expanded platter samples live behind itself
            [glass prepareForExpansionOrDrag:expanded];
        }
    }
    if (gOrigContentTransitionExpanded) gOrigContentTransitionExpanded(self, _cmd, expanded);
    if ([self isKindOfClass:UIView.class]) {
        CC27ApplyTileGlass((UIView *)self);
    }
}

static void CC27ApplyRoundButtonGlass(UIView *btn) {
    if (!btn || CGRectIsEmpty(btn.bounds)) return;
    CC27SettingsSnapshot cfg = CC27CurrentSettings();
    BOOL active = cfg.enabled && cfg.glassEnabled;

    CC27GlassSurfaceView *glass = objc_getAssociatedObject(btn, kCC27RoundBtnGlassKey);
    if (!active) {
        if (glass) {
            CC27SetNativeBackdropPaused(btn, NO, glass);
            [glass removeFromSuperview];
            objc_setAssociatedObject(btn, kCC27RoundBtnGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

    if (!glass) {
        glass = [[CC27GlassSurfaceView alloc] initWithStyle:CC27GlassStyleSubdued shape:CC27GlassShapeCircle];
        glass.backdropGroupName = kCC27GridSharedBackdropGroupName;
        [btn insertSubview:glass atIndex:0];
        objc_setAssociatedObject(btn, kCC27RoundBtnGlassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    [UIView performWithoutAnimation:^{
        glass.frame = btn.bounds;
        [glass applyCornerRadius:(MIN(btn.bounds.size.width, btn.bounds.size.height) * 0.5) continuous:NO];
        [glass refreshAppearanceAndPerformance];
    }];
    CC27SetNativeBackdropPaused(btn, glass.isUsingLiveBackboardGlass, glass);
}

static void CC27HookRoundButtonLayout(id self, SEL _cmd) {
    if (gOrigRoundButtonLayout) gOrigRoundButtonLayout(self, _cmd);
    if ([self isKindOfClass:UIView.class]) {
        CC27ApplyRoundButtonGlass((UIView *)self);
    }
}

static void CC27EnsureOverlayChrome(UIViewController *vc) {
    if (!vc || !vc.isViewLoaded || CGRectIsEmpty(vc.view.bounds)) return;
    CC27SettingsSnapshot cfg = CC27CurrentSettings();
    UIView *root = vc.view;

    // Directly refresh iOS 16/17 overlayBackgroundView (MTMaterialView) as well as iOS 18+ CCUIOverlayBackgroundView
    @try {
        id bgObj = [vc valueForKey:@"overlayBackgroundView"];
        if (![bgObj isKindOfClass:UIView.class]) bgObj = [vc valueForKey:@"_backgroundView"];
        if ([bgObj isKindOfClass:UIView.class]) {
            CC27RefreshOverlayBackdropView((UIView *)bgObj);
        }
    } @catch (__unused NSException *ex) {
    }

    CC27HeaderOverlayView *header = objc_getAssociatedObject(vc, kCC27HeaderOverlayKey);
    CC27PageRailView *rail = objc_getAssociatedObject(vc, kCC27PageRailKey);
    CC27SecondaryPageOverlayView *secondary = objc_getAssociatedObject(vc, kCC27SecondaryOverlayKey);

    if (!cfg.enabled) {
        [header removeFromSuperview];
        [rail removeFromSuperview];
        [secondary removeFromSuperview];
        objc_setAssociatedObject(vc, kCC27HeaderOverlayKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(vc, kCC27PageRailKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(vc, kCC27SecondaryOverlayKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    UIEdgeInsets safe = root.safeAreaInsets;
    CGFloat topY = MAX(safe.top, 44.0) + 4.0;

    // 1. 27.3 Header Overlay ('+' edit/gallery & long-press Power button)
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
                    CC27GallerySheetView *sheet = [[CC27GallerySheetView alloc] initWithFrame:strongVC.view.bounds];
                    sheet.onSelectControl = ^(CC27ControlKind kind) {
                        CC27PageRailView *r = objc_getAssociatedObject(strongVC, kCC27PageRailKey);
                        NSUInteger targetPage = (r && r.selectedPageIndex > 0) ? r.selectedPageIndex : 1;
                        [[CC27LayoutStore sharedStore] addControlKind:kind toPage:targetPage];
                        if (r) r.selectedPageIndex = targetPage;
                        if (sec && targetPage < CC27LayoutStore.sharedStore.pages.count) {
                            sec.hidden = NO;
                            [sec displayPage:CC27LayoutStore.sharedStore.pages[targetPage] pageIndex:targetPage];
                        }
                    };
                    [sheet presentAnimatedInView:strongVC.view];
                }
            };
            header.onTriggerPowerButton = ^{
                [CC27ControlActions presentPowerActionSheetFrom:weakVC];
            };
            [root addSubview:header];
            objc_setAssociatedObject(vc, kCC27HeaderOverlayKey, header, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        header.hidden = NO;
        header.frame = CGRectMake(0.0, topY, root.bounds.size.width, 40.0);
        [root bringSubviewToFront:header];
        [header refreshGlass];
    } else if (header) {
        header.hidden = YES;
    }

    // 2. 27.3 Multi-Page Right-Edge Rail & Secondary Pages Overlay (Connectivity / Quick Utilities)
    if (cfg.multiPageEnabled) {
        if (!secondary) {
            secondary = [[CC27SecondaryPageOverlayView alloc] initWithFrame:CGRectZero];
            secondary.presenter = vc;
            secondary.hidden = YES;
            [root addSubview:secondary];
            objc_setAssociatedObject(vc, kCC27SecondaryOverlayKey, secondary, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        secondary.frame = CGRectMake(0.0, topY + 48.0, root.bounds.size.width, root.bounds.size.height - (topY + 64.0));

        if (!rail) {
            rail = [[CC27PageRailView alloc] initWithFrame:CGRectZero];
            [rail configureWithPages:CC27LayoutStore.sharedStore.pages];
            __weak UIViewController *weakVC = vc;
            rail.onSelectPage = ^(NSUInteger idx) {
                UIViewController *strongVC = weakVC;
                if (!strongVC) return;
                CC27SecondaryPageOverlayView *sec = objc_getAssociatedObject(strongVC, kCC27SecondaryOverlayKey);
                if (!sec) return;
                if (idx == 0) {
                    [UIView animateWithDuration:kCC27ScrollResponse
                                          delay:0.0
                         usingSpringWithDamping:kCC27ScrollDamping
                          initialSpringVelocity:0.0
                                        options:UIViewAnimationOptionAllowUserInteraction
                                     animations:^{ sec.alpha = 0.0; }
                                     completion:^(__unused BOOL finished) { sec.hidden = YES; }];
                } else if (idx < CC27LayoutStore.sharedStore.pages.count) {
                    [sec displayPage:CC27LayoutStore.sharedStore.pages[idx] pageIndex:idx];
                    sec.alpha = 0.0;
                    sec.hidden = NO;
                    [strongVC.view bringSubviewToFront:sec];
                    CC27HeaderOverlayView *h = objc_getAssociatedObject(strongVC, kCC27HeaderOverlayKey);
                    CC27PageRailView *r = objc_getAssociatedObject(strongVC, kCC27PageRailKey);
                    if (h) [strongVC.view bringSubviewToFront:h];
                    if (r) [strongVC.view bringSubviewToFront:r];
                    [UIView animateWithDuration:kCC27ScrollResponse
                                          delay:0.0
                         usingSpringWithDamping:kCC27ScrollDamping
                          initialSpringVelocity:0.0
                                        options:UIViewAnimationOptionAllowUserInteraction
                                     animations:^{ sec.alpha = 1.0; }
                                     completion:nil];
                }
            };
            [root addSubview:rail];
            objc_setAssociatedObject(vc, kCC27PageRailKey, rail, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        rail.hidden = NO;
        CGFloat railH = 30.0 * MAX(CC27LayoutStore.sharedStore.pages.count, (NSUInteger)3) + 16.0;
        rail.frame = CGRectMake(root.bounds.size.width - 34.0, (root.bounds.size.height - railH) * 0.5, 28.0, railH);
        [root bringSubviewToFront:rail];
        [rail refreshGlass];
    } else {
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

static void CC27InstallFrontendHooks(void) {
    static BOOL gDoneHost = NO;
    if (gDoneHost) return;
    gDoneHost = YES;

    CC27PreferencesBootstrap();
    CC27InstallBackdropHooks();
    CC27InstallSliderGlassHooks();

    // 1. Module content platter container (27.3 Liquid Glass + shared backdrop group)
    Class containerCls = NSClassFromString(@"CCUIContentModuleContentContainerView");
    if (containerCls) {
        CC27InstallHook(containerCls, @selector(layoutSubviews),
                        (IMP)CC27HookContentLayout, (IMP *)&gOrigContentLayout);
        CC27InstallHook(containerCls, NSSelectorFromString(@"transitionToExpandedMode:"),
                        (IMP)CC27HookContentTransitionExpanded, (IMP *)&gOrigContentTransitionExpanded);
    }

    // 2. Round connectivity / action buttons
    Class roundCls = NSClassFromString(@"CCUIRoundButton");
    if (roundCls) {
        CC27InstallHook(roundCls, @selector(layoutSubviews),
                        (IMP)CC27HookRoundButtonLayout, (IMP *)&gOrigRoundButtonLayout);
    }

    // 3. Control Center overlay view controller (+/Power header, multi-page rail, gallery)
    Class overlayCls = NSClassFromString(@"CCUIModularControlCenterOverlayViewController");
    if (overlayCls) {
        CC27InstallHook(overlayCls, @selector(viewDidLayoutSubviews),
                        (IMP)CC27HookOverlayViewDidLayout, (IMP *)&gOrigOverlayViewDidLayout);
        CC27InstallHook(overlayCls, @selector(viewWillAppear:),
                        (IMP)CC27HookOverlayViewWillAppear, (IMP *)&gOrigOverlayViewWillAppear);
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
