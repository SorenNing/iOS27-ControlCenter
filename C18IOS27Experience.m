#import "C18IOS27Experience.h"
#import "C18HookRuntime.h"
#import "C18Five.h"
#import "C18Symbols27.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>
#import <stddef.h>
#import <stdint.h>

extern void MSHookMessageEx(Class, SEL, IMP, IMP *);

// Exact iOS 27.3 (24C5058a) Control Center Fluid Physics & Editing Constants
// Extracted from CCUIFluidPagingSettings, CCUIControlResizingSettings, CCUIEditingSettings.
static const CGFloat kCC27ScrollDamping = 0.64;
static const CGFloat kCC27ScrollResponse = 0.44;
static const CGFloat kCC27SettlingDamping = 0.62;
static const CGFloat kCC27SettlingResponse = 0.46;
static const CGFloat kCC27StretchDamping = 0.68;
static const CGFloat kCC27StretchResponse = 0.38;
static const CGFloat kCC27VelocityForMaxStretch = 900.0;
static const CGFloat kCC27MaxModuleSpreadDistance = 14.0;
static const CGFloat kCC27MaxOverscrollShift = 26.0;
static const CGFloat kCC27SettleOvershootMax = 11.0;
static const CGFloat kCC27VelocityStretchQuantum = 0.01;
static const CGFloat kCC27OversizeRubberband = 24.0;
static const CGFloat kCC27EditPulseWidth = 3.0;
static const CGFloat kCC27EditPulseDuration = 0.70;
static const CGFloat kCC27EditPulseMinAlpha = 0.08;

static char kCC27GrayPillKey;
static char kCC27PillStateKey;
static char kCC27HeaderGrayKey;
static char kCC27HeaderStateKey;
static char kCC27PlusTargetKey;
static char kCC27ResizeRimKey;
static char kCC27ResizeStateKey;
static char kCC27ElasticTrackKey;
static char kCC27ScrollStateKey;
static char kCC27SliderOvershootKey;
static char kCC27PressStateKey;

static BOOL gExpHooksFullyInstalled = NO;
static BOOL gExpRetryScheduled = NO;
static int gExpRetryCount = 0;

// Cached classes (resolved once at install; zero objc_getClass in hot paths)
static Class gClsShell;
static Class gClsPageCtrl;
static Class gClsPageInd;
static Class gClsModView;
static Class gClsCCUIButton;
static Class gClsTile;
static Class gClsRound;
static Class gClsFocusBtn;
static Class gClsAcc;
static Class gClsProm;
static Class gClsGalleryTile;
static Class gClsMediaRoute;
static Class gClsEditBorder;
static Class gClsResize;
static Class gClsSlider;

// Cached Ivar handles (resolved once at install; O(1) object_getIvar)
static Ivar gIvShellScroll;
static Ivar gIvShellPageViews;
static Ivar gIvShellPageControl;
static Ivar gIvShellPlus;
static Ivar gIvShellPower;
static Ivar gIvModTransform;
static Ivar gIvPageCtrlIndicators;
static Ivar gIvPageIndImageView;
static Ivar gIvEditBorderInner;
static Ivar gIvResizeMaterial;
static Ivar gIvResizeWhiteTint;
static Ivar gIvResizeContent;
static Ivar gIvResizeShape;

// Cached selectors
static SEL gSelIsEditing;
static SEL gSelIsExpanded;
static SEL gSelIsActive;
static SEL gSelImageView;
static SEL gSelIndicatorViews;
static SEL gSelIsScrubbing;
static SEL gSelHighlighted;

// Hook installation guards (strict one-time protection)
static BOOL gH_ShellPresent, gH_ShellSlideEnd, gH_ShellDismiss, gH_ShellLayout, gH_ShellSetEdit;
static BOOL gH_ScrollDidScroll, gH_ScrollEndDecel, gH_ScrollEndDrag, gH_PageCtrlDidChange;
static BOOL gH_PageCtrlLayout, gH_PageCtrlSetCur, gH_PageCtrlSetDisp, gH_PageCtrlSetScrub, gH_PageCtrlSetState;
static BOOL gH_PageIndSetActive, gH_PageIndVibrant, gH_PageIndLayout;
static BOOL gH_ModHighlight, gH_CCUIButtonHighlight;
static BOOL gH_TileHighlight, gH_RoundHighlight, gH_FocusBtnHighlight;
static BOOL gH_AccHighlight, gH_PromLayout, gH_PromUpdateStyle, gH_PromSetSel;
static BOOL gH_GalleryTileHighlight, gH_MediaRouteHighlight;
static BOOL gH_EditBorderPulse, gH_EditBorderUpdate;
static BOOL gH_ResizeInit, gH_ResizeRadius, gH_ResizeHighlight;
static BOOL gH_SliderContinue, gH_SliderEnd, gH_SliderCancel, gH_SliderSetVal;

// Original IMP slots
static IMP oShellPresent27, oShellSlideEnd27, oShellDismiss27, oShellLayout27, oShellSetEdit27;
static IMP oScrollDidScroll27, oScrollEndDecel27, oScrollEndDrag27, oPageCtrlDidChange27;
static IMP oPageCtrlLayout27, oPageCtrlSetCur27, oPageCtrlSetDisp27, oPageCtrlSetScrub27, oPageCtrlSetState27;
static IMP oPageIndSetActive27, oPageIndVibrant27, oPageIndLayout27;
static IMP oModHighlight27, oCCUIButtonHighlight27;
static IMP oTileHighlight27, oRoundHighlight27, oFocusBtnHighlight27;
static IMP oAccHighlight27, oPromLayout27, oPromUpdateStyle27, oPromSetSel27;
static IMP oGalleryTileHighlight27, oMediaRouteHighlight27;
static IMP oEditBorderPulse27, oEditBorderUpdate27;
static IMP oResizeInit27, oResizeRadius27, oResizeHighlight27;
static IMP oSliderContinue27, oSliderEnd27, oSliderCancel27, oSliderSetVal27;

@interface C18ExpScrollState : NSObject
@property (nonatomic) CGFloat lastOffsetY;
@property (nonatomic) CFTimeInterval lastTimestamp;
@property (nonatomic) CGFloat smoothedVelocity;
@property (nonatomic) CGFloat lastSign;
@property (nonatomic) CGFloat lastQuantizedNorm;
@property (nonatomic) CGFloat lastQuantizedRub;
@property (nonatomic) BOOL stretched;
@end
@implementation C18ExpScrollState
@end

@interface C18ExpPressState : NSObject
@property (nonatomic) CGFloat targetScale;
@end
@implementation C18ExpPressState
@end

@interface C18ExpHeaderState : NSObject
@property (nonatomic) CGRect lastBounds;
@property (nonatomic) BOOL lastDark;
@property (nonatomic) BOOL initialized;
@end
@implementation C18ExpHeaderState
@end

@interface C18ExpPillState : NSObject
@property (nonatomic, weak) UIView *lastActive;
@property (nonatomic) CGRect lastFrame;
@property (nonatomic) BOOL lastScrubbing;
@property (nonatomic) BOOL lastDark;
@property (nonatomic) BOOL initialized;
@end
@implementation C18ExpPillState
@end

@interface C18ExpResizeState : NSObject
@property (nonatomic) CGRect lastContentFrame;
@property (nonatomic) BOOL lastHighlighted;
@property (nonatomic) BOOL lastDark;
@property (nonatomic) BOOL initialized;
@end
@implementation C18ExpResizeState
@end

@interface C18ExpSliderState : NSObject
@property (nonatomic) CGFloat lastQuantizedRub;
@property (nonatomic) BOOL active;
@end
@implementation C18ExpSliderState
@end

@interface C18ExpPlusPressTarget : NSObject
- (void)handleTouchDown:(UIControl *)sender;
- (void)handleTouchUp:(UIControl *)sender;
@end

// Forward declarations for ALL static helpers (strict C99 rule)
static Ivar C18ExpResolveObjIvar(Class cls, const char *name);
static id C18ExpFastIvar(id obj, Ivar iv);
static void C18ExpInitCachedMetadata(void);
static BOOL C18ExpIsDark(UIView *view);
static BOOL C18ExpShellIsEditing(id shell);
static BOOL C18ExpShellIsExpanded(id shell);
static CGFloat C18ExpClamp(CGFloat v, CGFloat lo, CGFloat hi);
static CGFloat C18ExpRubberband(CGFloat excess, CGFloat range);
static CASpringAnimation *C18ExpMakeFluidSpring(NSString *keyPath, CGFloat dampingRatio, CGFloat response, CGFloat initialVelocity);
static void C18ExpSettleLayerTransformY(CALayer *layer, CGFloat fromOffsetY, CGFloat dampingRatio, CGFloat response, CGFloat initialVelocity);
static UIView *C18ExpBounceTargetForView(UIView *view);
static void C18ExpAnimateSpringPress(UIView *view, BOOL highlighted, CGFloat pressedScale);
static void C18ExpConfigureScrollView(UIScrollView *sv);
static void C18ExpApplyScrollWave(id shell, UIScrollView *sv, CGFloat velocityY, CGFloat overscrollY);
static void C18ExpSettleScrollWave(id shell, BOOL animated, CGFloat overshootDir, CGFloat damping, CGFloat response);
static void C18ExpTriggerPresentBounce(id shell);
static void C18ExpStyleTopHeaderButton(UIView *button, BOOL attachPlusPress);
static void C18ExpSyncTopHeaderButtons(id shell);
static void C18ExpStylePageIndicator(UIView *indicator);
static void C18ExpUpdatePageControlPill(UIView *pageControl, BOOL animated);
static void C18ExpStyleEditBorder(UIView *borderView);
static void C18ExpStyleResizeHandle(UIView *handle);
static void C18ExpApplySliderOverdrag(UIView *slider, UITouch *touch);
static void C18ExpResetSliderElastic(UIView *slider, BOOL animated);
static void C18ExpInstallAllHooks(void);

// Hook function forward declarations (strict C99 rule)
static void H_ShellPresent(id self, SEL cmd);
static void H_ShellSlideEnd(id self, SEL cmd);
static void H_ShellDismiss(id self, SEL cmd);
static void H_ShellLayout(id self, SEL cmd);
static void H_ShellSetEdit(id self, SEL cmd, BOOL editing);
static void H_ScrollDidScroll(id self, SEL cmd, UIScrollView *sv);
static void H_ScrollEndDecel(id self, SEL cmd, UIScrollView *sv);
static void H_ScrollEndDrag(id self, SEL cmd, UIScrollView *sv, BOOL decelerate);
static void H_PageCtrlDidChange(id self, SEL cmd, id sender);
static void H_PageCtrlLayout(id self, SEL cmd);
static void H_PageCtrlSetCur(id self, SEL cmd, NSInteger page);
static void H_PageCtrlSetDisp(id self, SEL cmd, NSInteger page);
static void H_PageCtrlSetScrub(id self, SEL cmd, BOOL scrubbing);
static void H_PageCtrlSetState(id self, SEL cmd, NSInteger state);
static void H_PageIndSetActive(id self, SEL cmd, BOOL active);
static void H_PageIndVibrant(id self, SEL cmd);
static void H_PageIndLayout(id self, SEL cmd);
static void H_ModHighlight(id self, SEL cmd, BOOL highlighted);
static void H_CCUIButtonHighlight(id self, SEL cmd, BOOL highlighted);
static void H_TileHighlight(id self, SEL cmd, BOOL highlighted);
static void H_RoundHighlight(id self, SEL cmd, BOOL highlighted);
static void H_FocusBtnHighlight(id self, SEL cmd, BOOL highlighted);
static void H_AccHighlight(id self, SEL cmd, BOOL highlighted);
static void H_PromLayout(id self, SEL cmd);
static void H_PromUpdateStyle(id self, SEL cmd);
static void H_PromSetSel(id self, SEL cmd, BOOL selected);
static void H_GalleryTileHighlight(id self, SEL cmd, BOOL highlighted);
static void H_MediaRouteHighlight(id self, SEL cmd, BOOL highlighted);
static void H_EditBorderPulse(id self, SEL cmd);
static void H_EditBorderUpdate(id self, SEL cmd, CGRect bounds, CGFloat radius);
static id H_ResizeInit(id self, SEL cmd, CGFloat radius);
static void H_ResizeRadius(id self, SEL cmd, CGFloat radius);
static void H_ResizeHighlight(id self, SEL cmd, BOOL highlighted);
static BOOL H_SliderContinue(id self, SEL cmd, UITouch *touch, UIEvent *event);
static void H_SliderEnd(id self, SEL cmd, UITouch *touch, UIEvent *event);
static void H_SliderCancel(id self, SEL cmd, UIEvent *event);
static void H_SliderSetVal(id self, SEL cmd, float value);

@implementation C18ExpPlusPressTarget
- (void)handleTouchDown:(UIControl *)sender {
    C18ExpAnimateSpringPress(sender, YES, 0.89);
}
- (void)handleTouchUp:(UIControl *)sender {
    C18ExpAnimateSpringPress(sender, NO, 0.89);
}
@end

#pragma mark - Cached Runtime Metadata & Helpers

static Ivar C18ExpResolveObjIvar(Class cls, const char *name) {
    if (!cls || !name) return NULL;
    Ivar iv = class_getInstanceVariable(cls, name);
    if (!iv) return NULL;
    const char *enc = ivar_getTypeEncoding(iv);
    if (!enc || enc[0] != '@' || enc[1] == '?') return NULL;
    return iv;
}

static id C18ExpFastIvar(id obj, Ivar iv) {
    if (!obj || !iv) return nil;
    return object_getIvar(obj, iv);
}

static void C18ExpInitCachedMetadata(void) {
    if (!gSelIsEditing) {
        gSelIsEditing = sel_registerName("isEditing");
        gSelIsExpanded = sel_registerName("isExpanded");
        gSelIsActive = sel_registerName("isActive");
        gSelImageView = sel_registerName("imageView");
        gSelIndicatorViews = sel_registerName("indicatorViews");
        gSelIsScrubbing = sel_registerName("isScrubbingInteraction");
        gSelHighlighted = sel_registerName("highlighted");
    }
    if (!gClsShell) gClsShell = objc_getClass("C18Shell");
    if (!gClsPageCtrl) gClsPageCtrl = objc_getClass("C18PageControl");
    if (!gClsPageInd) gClsPageInd = objc_getClass("C18PageIndicatorView");
    if (!gClsModView) gClsModView = objc_getClass("C18ModuleView");
    if (!gClsCCUIButton) gClsCCUIButton = objc_getClass("CCUIButtonModuleView");
    if (!gClsTile) gClsTile = objc_getClass("C18Tile");
    if (!gClsRound) gClsRound = objc_getClass("C18RoundButton");
    if (!gClsFocusBtn) gClsFocusBtn = objc_getClass("C18FocusButton");
    if (!gClsAcc) gClsAcc = objc_getClass("C18AccessoryButton");
    if (!gClsProm) gClsProm = objc_getClass("C18ProminentButton");
    if (!gClsGalleryTile) gClsGalleryTile = objc_getClass("C18GalleryTileView");
    if (!gClsMediaRoute) gClsMediaRoute = objc_getClass("C18MediaRouteButton");
    if (!gClsEditBorder) gClsEditBorder = objc_getClass("C18EditBorderView");
    if (!gClsResize) gClsResize = objc_getClass("C18ResizeHandle");
    if (!gClsSlider) gClsSlider = objc_getClass("CCUIContinuousSliderView") ?: objc_getClass("CCUIBaseSliderView");

    if (gClsShell && !gIvShellScroll) {
        gIvShellScroll = C18ExpResolveObjIvar(gClsShell, "_scroll");
        gIvShellPageViews = C18ExpResolveObjIvar(gClsShell, "_pageViews");
        gIvShellPageControl = C18ExpResolveObjIvar(gClsShell, "_pageControl");
        gIvShellPlus = C18ExpResolveObjIvar(gClsShell, "_plus");
        gIvShellPower = C18ExpResolveObjIvar(gClsShell, "_power");
    }
    if (gClsModView && !gIvModTransform) {
        gIvModTransform = C18ExpResolveObjIvar(gClsModView, "_transformContainer");
    }
    if (gClsPageCtrl && !gIvPageCtrlIndicators) {
        gIvPageCtrlIndicators = C18ExpResolveObjIvar(gClsPageCtrl, "_indicators");
    }
    if (gClsPageInd && !gIvPageIndImageView) {
        gIvPageIndImageView = C18ExpResolveObjIvar(gClsPageInd, "_imageView");
    }
    if (gClsEditBorder && !gIvEditBorderInner) {
        gIvEditBorderInner = C18ExpResolveObjIvar(gClsEditBorder, "_border");
    }
    if (gClsResize && !gIvResizeMaterial) {
        gIvResizeMaterial = C18ExpResolveObjIvar(gClsResize, "_material");
        gIvResizeWhiteTint = C18ExpResolveObjIvar(gClsResize, "_whiteTint");
        gIvResizeContent = C18ExpResolveObjIvar(gClsResize, "_content");
        gIvResizeShape = C18ExpResolveObjIvar(gClsResize, "_shape");
    }
}

static BOOL C18ExpIsDark(UIView *view) {
    UIUserInterfaceStyle style = view ? view.traitCollection.userInterfaceStyle : UIUserInterfaceStyleUnspecified;
    if (style == UIUserInterfaceStyleUnspecified) {
        style = UIScreen.mainScreen.traitCollection.userInterfaceStyle;
    }
    return style == UIUserInterfaceStyleDark;
}

static BOOL C18ExpShellIsEditing(id shell) {
    if (!shell) return NO;
    return C18FiveBool(shell, gSelIsEditing);
}

static BOOL C18ExpShellIsExpanded(id shell) {
    if (!shell) return NO;
    return C18FiveBool(shell, gSelIsExpanded);
}

static CGFloat C18ExpClamp(CGFloat v, CGFloat lo, CGFloat hi) {
    if (!isfinite(v)) return lo;
    return v < lo ? lo : (v > hi ? hi : v);
}

static CGFloat C18ExpRubberband(CGFloat excess, CGFloat range) {
    if (!isfinite(excess) || fabs(excess) < 0.01 || range <= 0.1) return 0.0;
    CGFloat sign = excess < 0.0 ? -1.0 : 1.0;
    CGFloat a = fabs(excess);
    return sign * (1.0 - (1.0 / ((a * 0.55 / range) + 1.0)));
}

// Convert Apple SBFFluidBehaviorSettings (dampingRatio, response) directly into
// exact hardware-paced 120Hz CASpringAnimation parameters:
//   omega = 2*pi / response, stiffness = omega^2, damping = 2 * dampingRatio * omega.
static CASpringAnimation *C18ExpMakeFluidSpring(NSString *keyPath, CGFloat dampingRatio, CGFloat response, CGFloat initialVelocity) {
    CGFloat safeResp = MAX(response, 0.12);
    CGFloat omega = (2.0 * M_PI) / safeResp;
    CASpringAnimation *anim = [CASpringAnimation animationWithKeyPath:keyPath];
    anim.mass = 1.0;
    anim.stiffness = omega * omega;
    anim.damping = 2.0 * C18ExpClamp(dampingRatio, 0.40, 1.0) * omega;
    anim.initialVelocity = C18ExpClamp(initialVelocity, -12.0, 12.0);
    anim.duration = anim.settlingDuration;
    if (@available(iOS 15.0, *)) {
        anim.preferredFrameRateRange = CAFrameRateRangeMake(80.0f, 120.0f, 120.0f);
    }
    return anim;
}

static void C18ExpSettleLayerTransformY(CALayer *layer, CGFloat fromOffsetY, CGFloat dampingRatio, CGFloat response, CGFloat initialVelocity) {
    if (!layer) return;
    CALayer *pres = layer.presentationLayer;
    CGFloat liveY = pres ? pres.transform.m42 : layer.transform.m42;
    CGFloat startY = (fabs(liveY) > 0.25) ? liveY : fromOffsetY;
    if (!isfinite(startY) || fabs(startY) < 0.25) {
        if (!CATransform3DEqualToTransform(layer.transform, CATransform3DIdentity)) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            layer.transform = CATransform3DIdentity;
            [CATransaction commit];
        }
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.transform = CATransform3DIdentity;
    [CATransaction commit];

    CASpringAnimation *spring = C18ExpMakeFluidSpring(@"transform.translation.y", dampingRatio, response, initialVelocity);
    spring.fromValue = @(startY);
    spring.toValue = @(0.0);
    [layer addAnimation:spring forKey:@"cc27.fluidSettle"];
}

#pragma mark - Tactile 27.3 Underdamped Spring Press

static UIView *C18ExpBounceTargetForView(UIView *view) {
    if (![view isKindOfClass:UIView.class]) return nil;
    if (gClsModView) {
        UIView *cur = view;
        for (int i = 0; i < 6 && cur; i++) {
            if ([cur isKindOfClass:gClsModView]) {
                UIView *tc = C18ExpFastIvar(cur, gIvModTransform);
                return [tc isKindOfClass:UIView.class] ? tc : cur;
            }
            cur = cur.superview;
        }
    }
    return view;
}

static void C18ExpAnimateSpringPress(UIView *view, BOOL highlighted, CGFloat pressedScale) {
    if (!NSThread.isMainThread || ![view isKindOfClass:UIView.class] || !view.window) return;
    id shell = C18FiveLiveShell();
    if (C18ExpShellIsEditing(shell)) return;

    C18ExpPressState *ps = objc_getAssociatedObject(view, &kCC27PressStateKey);
    if (!ps) {
        if (!highlighted) return;
        ps = [C18ExpPressState new];
        ps.targetScale = 1.0;
        objc_setAssociatedObject(view, &kCC27PressStateKey, ps, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGFloat nextScale = highlighted ? pressedScale : 1.0;
    if (fabs(ps.targetScale - nextScale) < 0.001) return;
    CGFloat prevScale = ps.targetScale;
    ps.targetScale = nextScale;

    CALayer *layer = view.layer;
    if (!layer) return;

    CALayer *pres = layer.presentationLayer;
    CGFloat fromScale = prevScale;
    if (pres) {
        CGFloat live = hypot(pres.transform.m11, pres.transform.m12);
        if (isfinite(live) && live >= 0.70 && live <= 1.35) {
            fromScale = live;
        }
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    view.transform = highlighted ? CGAffineTransformMakeScale(nextScale, nextScale) : CGAffineTransformIdentity;
    [CATransaction commit];

    // Crisp tactile press-in and visibly bouncy underdamped release (zero main-thread timer).
    CGFloat damping = highlighted ? 0.80 : 0.56;
    CGFloat response = highlighted ? 0.16 : 0.36;
    CGFloat initVel = highlighted ? 0.0 : 3.5;
    CASpringAnimation *spring = C18ExpMakeFluidSpring(@"transform.scale", damping, response, initVel);
    spring.fromValue = @(fromScale);
    spring.toValue = @(nextScale);
    [layer addAnimation:spring forKey:@"cc27.press"];
}

#pragma mark - Authentic 27.3 Translation-Only Fluid Paging Wave (Zero Backdrop Reallocation!)

static void C18ExpConfigureScrollView(UIScrollView *sv) {
    if (![sv isKindOfClass:UIScrollView.class]) return;
    if (!sv.bounces) sv.bounces = YES;
    if (!sv.alwaysBounceVertical) sv.alwaysBounceVertical = YES;
}

// Strictly translation-only: NEVER scales pageView or any ancestor of CABackdropLayer!
// Scaling CABackdropLayer containers forces QuartzCore to reallocate & recapture 20+
// glass textures every frame (causing severe stutter and heat). Pure vertical translation
// stays 100% on the hardware compositor fast path at 120Hz with zero extra GPU work.
static void C18ExpApplyScrollWave(id shell, UIScrollView *sv, CGFloat velocityY, CGFloat overscrollY) {
    if (!NSThread.isMainThread || !shell || !sv) return;
    if (C18ExpShellIsEditing(shell) || C18ExpShellIsExpanded(shell)) {
        C18ExpSettleScrollWave(shell, NO, 0.0, kCC27StretchDamping, kCC27StretchResponse);
        return;
    }

    NSArray *pages = C18ExpFastIvar(shell, gIvShellPageViews);
    if (![pages isKindOfClass:NSArray.class] || !pages.count) return;

    CGFloat effectiveVel = (fabs(velocityY) < 25.0) ? 0.0 : velocityY;
    CGFloat velNorm = C18ExpClamp(effectiveVel / kCC27VelocityForMaxStretch, -1.0, 1.0);
    CGFloat rubNorm = C18ExpRubberband(overscrollY, kCC27OversizeRubberband);
    CGFloat rawNorm = C18ExpClamp(velNorm * 0.85 + rubNorm * 0.95, -1.0, 1.0);

    CGFloat qNorm = round(rawNorm / kCC27VelocityStretchQuantum) * kCC27VelocityStretchQuantum;
    CGFloat qRub = round(rubNorm / kCC27VelocityStretchQuantum) * kCC27VelocityStretchQuantum;

    C18ExpScrollState *st = objc_getAssociatedObject(shell, &kCC27ScrollStateKey);
    if (!st) {
        st = [C18ExpScrollState new];
        objc_setAssociatedObject(shell, &kCC27ScrollStateKey, st, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (fabs(qNorm) >= kCC27VelocityStretchQuantum) {
        st.lastSign = (qNorm >= 0.0) ? 1.0 : -1.0;
    }

    if (fabs(qNorm) < kCC27VelocityStretchQuantum && fabs(qRub) < kCC27VelocityStretchQuantum) {
        if (st.stretched) {
            C18ExpSettleScrollWave(shell, YES, st.lastSign, kCC27StretchDamping, kCC27StretchResponse);
        }
        return;
    }

    if (st.stretched && fabs(qNorm - st.lastQuantizedNorm) < 0.008 && fabs(qRub - st.lastQuantizedRub) < 0.008) {
        return;
    }
    st.stretched = YES;
    st.lastQuantizedNorm = qNorm;
    st.lastQuantizedRub = qRub;

    CGFloat rubShiftY = -qRub * kCC27MaxOverscrollShift;
    CGRect visRect = CGRectInset(sv.bounds, 0.0, -sv.bounds.size.height * 0.25);
    CGFloat midY = CGRectGetMidY(sv.bounds);
    CGFloat halfH = MAX(sv.bounds.size.height * 0.5, 1.0);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (UIView *pageView in pages) {
        if (![pageView isKindOfClass:UIView.class] || pageView.hidden) continue;
        if (!CGRectIntersectsRect(pageView.frame, visRect)) continue;

        CGFloat pageOriginY = pageView.frame.origin.y;
        for (UIView *sub in pageView.subviews) {
            if (!sub || sub.hidden) continue;
            UIView *tc = (gClsModView && [sub isKindOfClass:gClsModView]) ? C18ExpFastIvar(sub, gIvModTransform) : nil;
            UIView *target = [tc isKindOfClass:UIView.class] ? tc : sub;
            CGFloat relY = C18ExpClamp(((CGRectGetMidY(sub.frame) + pageOriginY) - midY) / halfH, -1.0, 1.0);
            CGFloat waveY = rubShiftY + relY * qNorm * kCC27MaxModuleSpreadDistance;
            CALayer *ml = target.layer;
            [ml removeAnimationForKey:@"cc27.fluidSettle"];
            ml.transform = CATransform3DMakeTranslation(0.0, waveY, 0.0);
            objc_setAssociatedObject(target, &kCC27ElasticTrackKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    [CATransaction commit];
}

static void C18ExpSettleScrollWave(id shell, BOOL animated, CGFloat overshootDir, CGFloat damping, CGFloat response) {
    if (!NSThread.isMainThread || !shell) return;
    C18ExpScrollState *st = objc_getAssociatedObject(shell, &kCC27ScrollStateKey);
    if (st) {
        st.stretched = NO;
        st.smoothedVelocity = 0.0;
        st.lastQuantizedNorm = 0.0;
        st.lastQuantizedRub = 0.0;
    }

    NSArray *pages = C18ExpFastIvar(shell, gIvShellPageViews);
    if (![pages isKindOfClass:NSArray.class]) return;
    UIScrollView *sv = C18ExpFastIvar(shell, gIvShellScroll);
    CGRect visRect = [sv isKindOfClass:UIScrollView.class]
        ? CGRectInset(sv.bounds, 0.0, -sv.bounds.size.height * 0.15)
        : CGRectZero;
    CGFloat midY = [sv isKindOfClass:UIScrollView.class] ? CGRectGetMidY(sv.bounds) : 0.0;
    CGFloat halfH = [sv isKindOfClass:UIScrollView.class] ? MAX(sv.bounds.size.height * 0.5, 1.0) : 400.0;

    for (UIView *pageView in pages) {
        if (![pageView isKindOfClass:UIView.class]) continue;
        BOOL visiblePage = !pageView.hidden && (CGRectIsEmpty(visRect) || CGRectIntersectsRect(pageView.frame, visRect));
        CGFloat pageOriginY = pageView.frame.origin.y;
        for (UIView *sub in pageView.subviews) {
            if (!sub) continue;
            UIView *tc = (gClsModView && [sub isKindOfClass:gClsModView]) ? C18ExpFastIvar(sub, gIvModTransform) : nil;
            UIView *target = [tc isKindOfClass:UIView.class] ? tc : sub;
            BOOL wasTracked = (objc_getAssociatedObject(target, &kCC27ElasticTrackKey) != nil);
            if (wasTracked) {
                objc_setAssociatedObject(target, &kCC27ElasticTrackKey, nil, OBJC_ASSOCIATION_ASSIGN);
            }
            if (!wasTracked && !(animated && visiblePage && fabs(overshootDir) > 0.1)) {
                continue;
            }
            if (animated && target.window && !sub.hidden) {
                CGFloat relY = C18ExpClamp(((CGRectGetMidY(sub.frame) + pageOriginY) - midY) / halfH, -1.0, 1.0);
                // Stagger response slightly by vertical position for authentic fluid wave settle.
                CGFloat rowResp = response + (relY + 1.0) * 0.035;
                CGFloat kickY = (fabs(overshootDir) > 0.1) ? (-overshootDir * (kCC27SettleOvershootMax * (0.65 + 0.35 * fabs(relY)))) : 0.0;
                CGFloat initVel = (fabs(overshootDir) > 0.1) ? (-overshootDir * 2.2) : 0.0;
                C18ExpSettleLayerTransformY(target.layer, kickY, damping, rowResp, initVel);
            } else {
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                [target.layer removeAnimationForKey:@"cc27.fluidSettle"];
                target.layer.transform = CATransform3DIdentity;
                [CATransaction commit];
            }
        }
    }
}

static void C18ExpTriggerPresentBounce(id shell) {
    if (!NSThread.isMainThread || !shell) return;
    if (C18ExpShellIsEditing(shell) || C18ExpShellIsExpanded(shell)) return;
    NSArray *pages = C18ExpFastIvar(shell, gIvShellPageViews);
    UIScrollView *sv = C18ExpFastIvar(shell, gIvShellScroll);
    if (![pages isKindOfClass:NSArray.class] || !pages.count) return;
    CGRect visRect = [sv isKindOfClass:UIScrollView.class]
        ? CGRectInset(sv.bounds, 0.0, -40.0)
        : CGRectZero;
    CGFloat minY = [sv isKindOfClass:UIScrollView.class] ? CGRectGetMinY(sv.bounds) : 0.0;
    CGFloat spanH = [sv isKindOfClass:UIScrollView.class] ? MAX(sv.bounds.size.height, 1.0) : 800.0;

    for (UIView *pageView in pages) {
        if (![pageView isKindOfClass:UIView.class] || pageView.hidden) continue;
        if (!CGRectIsEmpty(visRect) && !CGRectIntersectsRect(pageView.frame, visRect)) continue;
        CGFloat pageOriginY = pageView.frame.origin.y;
        for (UIView *sub in pageView.subviews) {
            if (!sub || sub.hidden) continue;
            UIView *tc = (gClsModView && [sub isKindOfClass:gClsModView]) ? C18ExpFastIvar(sub, gIvModTransform) : nil;
            UIView *target = [tc isKindOfClass:UIView.class] ? tc : sub;
            CGFloat normRow = C18ExpClamp(((CGRectGetMidY(sub.frame) + pageOriginY) - minY) / spanH, 0.0, 1.0);
            CGFloat dropY = -7.0 - normRow * 5.0;
            CGFloat rowResp = 0.40 + normRow * 0.06;
            C18ExpSettleLayerTransformY(target.layer, dropY, 0.62, rowResp, 2.0);
        }
    }
}

#pragma mark - Top Header Neutral Gray Disc (NO White Tint, NO Outer White Border, ZERO Blur Cost)

static void C18ExpStyleTopHeaderButton(UIView *button, BOOL attachPlusPress) {
    if (!NSThread.isMainThread || ![button isKindOfClass:UIView.class]) return;
    if (gClsAcc && [button isKindOfClass:gClsAcc]) return;
    CGRect b = button.bounds;
    if (!isfinite(b.size.width) || !isfinite(b.size.height) || b.size.width < 16.0 || b.size.height < 16.0) {
        return;
    }

    if (attachPlusPress && [button isKindOfClass:UIControl.class]) {
        C18ExpPlusPressTarget *target = objc_getAssociatedObject(button, &kCC27PlusTargetKey);
        if (!target) {
            target = [C18ExpPlusPressTarget new];
            objc_setAssociatedObject(button, &kCC27PlusTargetKey, target, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            UIControl *ctrl = (UIControl *)button;
            [ctrl addTarget:target action:@selector(handleTouchDown:) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
            [ctrl addTarget:target action:@selector(handleTouchUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
        }
    }

    BOOL dark = C18ExpIsDark(button);
    C18ExpHeaderState *hs = objc_getAssociatedObject(button, &kCC27HeaderStateKey);
    UIView *disc = objc_getAssociatedObject(button, &kCC27HeaderGrayKey);
    if (hs && hs.initialized && disc && disc.superview == button &&
        CGRectEqualToRect(hs.lastBounds, b) && hs.lastDark == dark) {
        if (button.subviews.firstObject != disc) {
            [button sendSubviewToBack:disc];
        }
        return;
    }

    if (button.clipsToBounds) button.clipsToBounds = NO;

    // Lightweight neutral dark-translucent gray circle matching original native tone.
    // Zero UIVisualEffectView backdrop cost, zero pure-white overlay, zero outer white border.
    CGFloat side = MAX(b.size.width, b.size.height) + 4.0;
    CGRect discFrame = CGRectMake(CGRectGetMidX(b) - side * 0.5,
                                  CGRectGetMidY(b) - side * 0.5,
                                  side, side);
    if (!disc || disc.superview != button) {
        disc = [[UIView alloc] initWithFrame:discFrame];
        disc.userInteractionEnabled = NO;
        disc.clipsToBounds = YES;
        disc.layer.cornerCurve = kCACornerCurveCircular;
        disc.layer.borderWidth = 0.0;
        disc.layer.borderColor = NULL;
        objc_setAssociatedObject(button, &kCC27HeaderGrayKey, disc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [button insertSubview:disc atIndex:0];
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    disc.frame = discFrame;
    disc.layer.cornerRadius = side * 0.5;
    disc.backgroundColor = [UIColor colorWithWhite:0.18 alpha:(dark ? 0.42 : 0.34)];
    disc.layer.borderWidth = 0.0;
    disc.layer.borderColor = NULL;
    [CATransaction commit];

    if (button.subviews.firstObject != disc) {
        [button sendSubviewToBack:disc];
    }

    if (!hs) {
        hs = [C18ExpHeaderState new];
        objc_setAssociatedObject(button, &kCC27HeaderStateKey, hs, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    hs.lastBounds = b;
    hs.lastDark = dark;
    hs.initialized = YES;
}

static void C18ExpSyncTopHeaderButtons(id shell) {
    if (!shell) return;
    UIView *plusBtn = C18ExpFastIvar(shell, gIvShellPlus);
    UIView *powerBtn = C18ExpFastIvar(shell, gIvShellPower);
    if ([plusBtn isKindOfClass:UIView.class]) {
        C18ExpStyleTopHeaderButton(plusBtn, YES);
    }
    if ([powerBtn isKindOfClass:UIView.class]) {
        C18ExpStyleTopHeaderButton(powerBtn, NO);
    }
}

#pragma mark - Side Page Control (Neutral Gray Active Pill, Zero White Ring, Zero Blur Cost)

static void C18ExpStylePageIndicator(UIView *indicator) {
    if (!NSThread.isMainThread || ![indicator isKindOfClass:UIView.class]) return;
    BOOL active = C18FiveBool(indicator, gSelIsActive);
    UIImageView *iv = C18FiveObject(indicator, gSelImageView);
    if (![iv isKindOfClass:UIImageView.class]) {
        iv = C18ExpFastIvar(indicator, gIvPageIndImageView);
    }
    if ([iv isKindOfClass:UIImageView.class]) {
        CGFloat wantAlpha = active ? 1.0 : 0.50;
        if (iv.layer.filters.count > 0) iv.layer.filters = nil;
        if (iv.layer.compositingFilter) iv.layer.compositingFilter = nil;
        if (iv.tintColor != UIColor.whiteColor) iv.tintColor = UIColor.whiteColor;
        if (fabs(iv.alpha - wantAlpha) > 0.005) iv.alpha = wantAlpha;
    }
    if (indicator.layer.filters.count > 0) indicator.layer.filters = nil;
    if (indicator.alpha < 0.995) indicator.alpha = 1.0;
}

static void C18ExpUpdatePageControlPill(UIView *pageControl, BOOL animated) {
    if (!NSThread.isMainThread || ![pageControl isKindOfClass:UIView.class]) return;
    NSArray *indicators = C18FiveObject(pageControl, gSelIndicatorViews);
    if (![indicators isKindOfClass:NSArray.class] || !indicators.count) {
        indicators = C18ExpFastIvar(pageControl, gIvPageCtrlIndicators);
    }
    if (![indicators isKindOfClass:NSArray.class] || !indicators.count) return;

    UIView *activeInd = nil;
    CGRect unionRect = CGRectNull;
    for (UIView *ind in indicators) {
        if (![ind isKindOfClass:UIView.class]) continue;
        C18ExpStylePageIndicator(ind);
        if (C18FiveBool(ind, gSelIsActive)) {
            activeInd = ind;
        }
    }
    if (!activeInd) activeInd = indicators.firstObject;
    if (!activeInd) return;

    BOOL scrubbing = C18FiveBool(pageControl, gSelIsScrubbing);
    UIView *container = activeInd.superview ?: pageControl;
    CGRect targetRect = (activeInd.superview == container)
        ? activeInd.frame
        : [container convertRect:activeInd.bounds fromView:activeInd];
    if (!isfinite(targetRect.origin.x) || targetRect.size.width < 2.0 || targetRect.size.height < 2.0) return;

    CGFloat pillW = MAX(targetRect.size.width + 10.0, 24.0);
    CGFloat pillH = MAX(targetRect.size.height + 10.0, 24.0);
    CGRect pillFrame = CGRectMake(CGRectGetMidX(targetRect) - pillW * 0.5,
                                  CGRectGetMidY(targetRect) - pillH * 0.5,
                                  pillW, pillH);
    if (scrubbing) {
        for (UIView *ind in indicators) {
            if (![ind isKindOfClass:UIView.class]) continue;
            CGRect r = (ind.superview == container) ? ind.frame : [container convertRect:ind.bounds fromView:ind];
            if (isfinite(r.origin.x) && r.size.width > 0.5 && r.size.height > 0.5) {
                unionRect = CGRectIsNull(unionRect) ? r : CGRectUnion(unionRect, r);
            }
        }
        if (!CGRectIsNull(unionRect)) {
            CGFloat rw = MAX(unionRect.size.width + 14.0, 28.0);
            pillFrame = CGRectMake(CGRectGetMidX(unionRect) - rw * 0.5,
                                   CGRectGetMinY(unionRect) - 8.0,
                                   rw,
                                   unionRect.size.height + 16.0);
        }
    }

    BOOL dark = C18ExpIsDark(pageControl);
    C18ExpPillState *ps = objc_getAssociatedObject(pageControl, &kCC27PillStateKey);
    UIView *pill = objc_getAssociatedObject(pageControl, &kCC27GrayPillKey);
    if (ps && ps.initialized && pill && pill.superview == container &&
        ps.lastActive == activeInd && ps.lastScrubbing == scrubbing &&
        ps.lastDark == dark && CGRectEqualToRect(ps.lastFrame, pillFrame)) {
        return;
    }

    BOOL created = NO;
    if (!pill || pill.superview != container) {
        pill = [[UIView alloc] initWithFrame:pillFrame];
        pill.userInteractionEnabled = NO;
        pill.clipsToBounds = YES;
        pill.layer.cornerCurve = kCACornerCurveContinuous;
        pill.layer.borderWidth = 0.0;
        pill.layer.borderColor = NULL;
        objc_setAssociatedObject(pageControl, &kCC27GrayPillKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [container insertSubview:pill atIndex:0];
        pill.layer.cornerRadius = MIN(pillFrame.size.width, pillFrame.size.height) * 0.5;
        created = YES;
    }
    if (container.subviews.firstObject != pill) {
        [container sendSubviewToBack:pill];
    }

    // Neutral dark-translucent gray pill, no white tint, no outer white border.
    UIColor *fillCol = scrubbing
        ? [UIColor colorWithWhite:0.18 alpha:(dark ? 0.52 : 0.44)]
        : [UIColor colorWithWhite:0.18 alpha:(dark ? 0.42 : 0.34)];
    CGFloat targetRadius = MIN(pillFrame.size.width, pillFrame.size.height) * 0.5;

    if (animated && !created && pill.window) {
        CALayer *pl = pill.layer;
        CALayer *pres = pl.presentationLayer ?: pl;
        CGPoint fromPos = pres.position;
        CGRect fromBounds = pres.bounds;
        CGPoint toPos = CGPointMake(CGRectGetMidX(pillFrame), CGRectGetMidY(pillFrame));
        CGRect toBounds = CGRectMake(0.0, 0.0, pillFrame.size.width, pillFrame.size.height);

        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        pill.frame = pillFrame;
        pl.cornerRadius = targetRadius;
        pill.backgroundColor = fillCol;
        [CATransaction commit];

        if (!CGPointEqualToPoint(fromPos, toPos)) {
            CASpringAnimation *posAnim = C18ExpMakeFluidSpring(@"position", kCC27ScrollDamping, kCC27ScrollResponse, 0.0);
            posAnim.fromValue = [NSValue valueWithCGPoint:fromPos];
            posAnim.toValue = [NSValue valueWithCGPoint:toPos];
            [pl addAnimation:posAnim forKey:@"cc27.pillPos"];
        }
        if (!CGRectEqualToRect(fromBounds, toBounds)) {
            CASpringAnimation *bndAnim = C18ExpMakeFluidSpring(@"bounds", kCC27ScrollDamping, kCC27ScrollResponse, 0.0);
            bndAnim.fromValue = [NSValue valueWithCGRect:fromBounds];
            bndAnim.toValue = [NSValue valueWithCGRect:toBounds];
            [pl addAnimation:bndAnim forKey:@"cc27.pillBnd"];
        }
    } else {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        pill.frame = pillFrame;
        pill.layer.cornerRadius = targetRadius;
        pill.backgroundColor = fillCol;
        [CATransaction commit];
    }

    if (!ps) {
        ps = [C18ExpPillState new];
        objc_setAssociatedObject(pageControl, &kCC27PillStateKey, ps, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    ps.lastActive = activeInd;
    ps.lastFrame = pillFrame;
    ps.lastScrubbing = scrubbing;
    ps.lastDark = dark;
    ps.initialized = YES;
}

#pragma mark - Edit Mode Border & Translucent Liquid Glass Resize Handle

static void C18ExpStyleEditBorder(UIView *borderView) {
    if (!NSThread.isMainThread || ![borderView isKindOfClass:UIView.class]) return;
    UIView *inner = C18ExpFastIvar(borderView, gIvEditBorderInner);
    if (![inner isKindOfClass:UIView.class]) return;
    CALayer *layer = inner.layer;
    if (!layer) return;
    if (layer.borderWidth > 0.1 && fabs(layer.borderWidth - kCC27EditPulseWidth) > 0.25) {
        layer.borderWidth = kCC27EditPulseWidth;
    }
    for (NSString *key in [layer animationKeys]) {
        CAAnimation *anim = [layer animationForKey:key];
        if ([anim isKindOfClass:CABasicAnimation.class]) {
            CABasicAnimation *ba = (CABasicAnimation *)anim;
            if ([ba.keyPath isEqualToString:@"opacity"] && ba.repeatCount > 1.0f &&
                fabs(ba.duration - kCC27EditPulseDuration) > 0.02) {
                CABasicAnimation *tuned = [ba copy];
                tuned.duration = kCC27EditPulseDuration;
                tuned.fromValue = @(kCC27EditPulseMinAlpha);
                [layer removeAnimationForKey:key];
                [layer addAnimation:tuned forKey:key];
                break;
            }
        }
    }
}

static void C18ExpStyleResizeHandle(UIView *handle) {
    if (!NSThread.isMainThread || ![handle isKindOfClass:UIView.class]) return;
    // Never mutate handle.center (managed strictly by C18GlassEditHandle.inc).
    BOOL dark = C18ExpIsDark(handle);
    BOOL hi = C18FiveBool(handle, gSelHighlighted);
    UIView *content = C18ExpFastIvar(handle, gIvResizeContent);
    CGRect contentFrame = [content isKindOfClass:UIView.class] ? content.frame : handle.bounds;

    C18ExpResizeState *rs = objc_getAssociatedObject(handle, &kCC27ResizeStateKey);
    CAShapeLayer *rim = objc_getAssociatedObject(handle, &kCC27ResizeRimKey);
    if (rs && rs.initialized && rim && rim.superlayer == handle.layer &&
        rs.lastDark == dark && rs.lastHighlighted == hi &&
        CGRectEqualToRect(rs.lastContentFrame, contentFrame)) {
        return;
    }

    UIView *material = C18ExpFastIvar(handle, gIvResizeMaterial);
    if ([material isKindOfClass:UIView.class]) {
        material.alpha = hi ? 0.52 : 0.24;
    }
    UIView *whiteTint = C18ExpFastIvar(handle, gIvResizeWhiteTint);
    if ([whiteTint isKindOfClass:UIView.class]) {
        whiteTint.alpha = hi ? 0.50 : (dark ? 0.18 : 0.24);
    }

    id shapeObj = C18ExpFastIvar(handle, gIvResizeShape);
    if ([content isKindOfClass:UIView.class] && [shapeObj isKindOfClass:CAShapeLayer.class]) {
        CAShapeLayer *shape = (CAShapeLayer *)shapeObj;
        if (!rim || rim.superlayer != handle.layer) {
            rim = [CAShapeLayer layer];
            rim.fillColor = NULL;
            rim.lineCap = kCALineCapRound;
            rim.lineJoin = kCALineJoinRound;
            objc_setAssociatedObject(handle, &kCC27ResizeRimKey, rim, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [handle.layer addSublayer:rim];
        }
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        rim.frame = contentFrame;
        rim.path = shape.path;
        rim.lineWidth = hi ? 1.6 : 1.1;
        rim.strokeColor = [UIColor colorWithWhite:1.0 alpha:(hi ? 0.90 : (dark ? 0.62 : 0.72))].CGColor;
        [CATransaction commit];
    }

    if (!rs) {
        rs = [C18ExpResizeState new];
        objc_setAssociatedObject(handle, &kCC27ResizeStateKey, rs, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    rs.lastContentFrame = contentFrame;
    rs.lastHighlighted = hi;
    rs.lastDark = dark;
    rs.initialized = YES;
}

#pragma mark - 27.3 Slider Overdrag Elasticity (Pure Translation, Zero Backdrop Scale!)

static void C18ExpApplySliderOverdrag(UIView *slider, UITouch *touch) {
    if (!NSThread.isMainThread || ![slider isKindOfClass:UIView.class] || !touch || !slider.window) return;
    id shell = C18FiveLiveShell();
    if (C18ExpShellIsEditing(shell)) return;

    CGRect b = slider.bounds;
    if (b.size.width < 12.0 || b.size.height < 12.0) return;
    CGPoint pt = [touch locationInView:slider];
    BOOL horizontal = (b.size.width > b.size.height * 1.15);

    CGFloat excess = 0.0;
    if (horizontal) {
        if (pt.x > b.size.width) excess = pt.x - b.size.width;
        else if (pt.x < 0.0) excess = pt.x;
    } else {
        if (pt.y < 0.0) excess = -pt.y;
        else if (pt.y > b.size.height) excess = -(pt.y - b.size.height);
    }

    C18ExpSliderState *ss = objc_getAssociatedObject(slider, &kCC27SliderOvershootKey);
    if (fabs(excess) < 1.5) {
        if (ss && ss.active) {
            C18ExpResetSliderElastic(slider, YES);
        }
        return;
    }

    CGFloat rub = C18ExpRubberband(excess, kCC27OversizeRubberband);
    CGFloat qRub = round(rub / kCC27VelocityStretchQuantum) * kCC27VelocityStretchQuantum;
    if (ss && ss.active && fabs(qRub - ss.lastQuantizedRub) < 0.008) {
        return;
    }
    if (!ss) {
        ss = [C18ExpSliderState new];
        objc_setAssociatedObject(slider, &kCC27SliderOvershootKey, ss, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    ss.active = YES;
    ss.lastQuantizedRub = qRub;

    CGFloat shift = qRub * 11.0;
    CATransform3D t = horizontal
        ? CATransform3DMakeTranslation(shift, 0.0, 0.0)
        : CATransform3DMakeTranslation(0.0, -shift, 0.0);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [slider.layer removeAnimationForKey:@"cc27.fluidSettle"];
    slider.layer.transform = t;
    [CATransaction commit];
}

static void C18ExpResetSliderElastic(UIView *slider, BOOL animated) {
    if (!NSThread.isMainThread || ![slider isKindOfClass:UIView.class]) return;
    C18ExpSliderState *ss = objc_getAssociatedObject(slider, &kCC27SliderOvershootKey);
    if (!ss || !ss.active) return;
    ss.active = NO;
    ss.lastQuantizedRub = 0.0;

    CALayer *layer = slider.layer;
    if (!layer) return;
    if (animated && slider.window) {
        CALayer *pres = layer.presentationLayer ?: layer;
        CATransform3D from = pres.transform;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        layer.transform = CATransform3DIdentity;
        [CATransaction commit];
        CASpringAnimation *spring = C18ExpMakeFluidSpring(@"transform", 0.58, 0.36, 0.0);
        spring.fromValue = [NSValue valueWithCATransform3D:from];
        spring.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
        [layer addAnimation:spring forKey:@"cc27.fluidSettle"];
    } else {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [layer removeAnimationForKey:@"cc27.fluidSettle"];
        layer.transform = CATransform3DIdentity;
        [CATransaction commit];
    }
}

#pragma mark - Hook Implementations

static void H_ShellPresent(id self, SEL cmd) {
    if (oShellPresent27) ((void(*)(id, SEL))oShellPresent27)(self, cmd);
    C18ExpConfigureScrollView(C18ExpFastIvar(self, gIvShellScroll));
    UIView *pc = C18ExpFastIvar(self, gIvShellPageControl);
    if ([pc isKindOfClass:UIView.class]) C18ExpUpdatePageControlPill(pc, NO);
    C18ExpSyncTopHeaderButtons(self);
    C18ExpTriggerPresentBounce(self);
}

static void H_ShellSlideEnd(id self, SEL cmd) {
    if (oShellSlideEnd27) ((void(*)(id, SEL))oShellSlideEnd27)(self, cmd);
    C18ExpTriggerPresentBounce(self);
}

static void H_ShellDismiss(id self, SEL cmd) {
    C18ExpSettleScrollWave(self, NO, 0.0, kCC27StretchDamping, kCC27StretchResponse);
    if (oShellDismiss27) ((void(*)(id, SEL))oShellDismiss27)(self, cmd);
}

static void H_ShellLayout(id self, SEL cmd) {
    if (oShellLayout27) ((void(*)(id, SEL))oShellLayout27)(self, cmd);
    C18ExpConfigureScrollView(C18ExpFastIvar(self, gIvShellScroll));
    UIView *pc = C18ExpFastIvar(self, gIvShellPageControl);
    if ([pc isKindOfClass:UIView.class]) C18ExpUpdatePageControlPill(pc, NO);
    C18ExpSyncTopHeaderButtons(self);
}

static void H_ShellSetEdit(id self, SEL cmd, BOOL editing) {
    if (editing) {
        C18ExpSettleScrollWave(self, NO, 0.0, kCC27StretchDamping, kCC27StretchResponse);
    }
    if (oShellSetEdit27) ((void(*)(id, SEL, BOOL))oShellSetEdit27)(self, cmd, editing);
    C18ExpSyncTopHeaderButtons(self);
}

static void H_ScrollDidScroll(id self, SEL cmd, UIScrollView *sv) {
    if (oScrollDidScroll27) ((void(*)(id, SEL, id))oScrollDidScroll27)(self, cmd, sv);
    if (![sv isKindOfClass:UIScrollView.class]) return;
    UIScrollView *shellScroll = C18ExpFastIvar(self, gIvShellScroll);
    if (shellScroll && sv != shellScroll) return;

    C18ExpScrollState *st = objc_getAssociatedObject(self, &kCC27ScrollStateKey);
    if (!st) {
        st = [C18ExpScrollState new];
        st.lastOffsetY = sv.contentOffset.y;
        st.lastTimestamp = CACurrentMediaTime();
        objc_setAssociatedObject(self, &kCC27ScrollStateKey, st, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval dt = now - st.lastTimestamp;
    CGFloat dy = sv.contentOffset.y - st.lastOffsetY;
    st.lastOffsetY = sv.contentOffset.y;
    st.lastTimestamp = now;

    if (dt > 0.001 && dt < 0.25) {
        CGFloat instVel = dy / (CGFloat)dt;
        st.smoothedVelocity = st.smoothedVelocity * 0.45 + instVel * 0.55;
        if (fabs(dy) > 0.5) st.lastSign = (dy > 0.0) ? 1.0 : -1.0;
    } else {
        st.smoothedVelocity = 0.0;
    }

    CGFloat minY = -sv.adjustedContentInset.top;
    CGFloat maxY = MAX(minY, sv.contentSize.height - sv.bounds.size.height + sv.adjustedContentInset.bottom);
    CGFloat overscroll = 0.0;
    if (sv.contentOffset.y < minY) overscroll = sv.contentOffset.y - minY;
    else if (sv.contentOffset.y > maxY) overscroll = sv.contentOffset.y - maxY;

    if (sv.isDragging || sv.isTracking || fabs(overscroll) > 0.5) {
        C18ExpApplyScrollWave(self, sv, st.smoothedVelocity, overscroll);
    } else if (st.stretched && fabs(st.smoothedVelocity) < 90.0) {
        C18ExpSettleScrollWave(self, YES, st.lastSign, kCC27SettlingDamping, kCC27SettlingResponse);
    }
}

static void H_ScrollEndDecel(id self, SEL cmd, UIScrollView *sv) {
    if (oScrollEndDecel27) ((void(*)(id, SEL, id))oScrollEndDecel27)(self, cmd, sv);
    C18ExpScrollState *st = objc_getAssociatedObject(self, &kCC27ScrollStateKey);
    CGFloat dir = st ? st.lastSign : 1.0;
    C18ExpSettleScrollWave(self, YES, dir, kCC27SettlingDamping, kCC27SettlingResponse);
}

static void H_ScrollEndDrag(id self, SEL cmd, UIScrollView *sv, BOOL decelerate) {
    if (oScrollEndDrag27) ((void(*)(id, SEL, id, BOOL))oScrollEndDrag27)(self, cmd, sv, decelerate);
    C18ExpScrollState *st = objc_getAssociatedObject(self, &kCC27ScrollStateKey);
    CGFloat dir = st ? st.lastSign : 1.0;
    if (!decelerate) {
        C18ExpSettleScrollWave(self, YES, dir, kCC27StretchDamping, kCC27StretchResponse);
    }
}

static void H_PageCtrlDidChange(id self, SEL cmd, id sender) {
    if (oPageCtrlDidChange27) ((void(*)(id, SEL, id))oPageCtrlDidChange27)(self, cmd, sender);
    C18ExpSettleScrollWave(self, YES, 1.0, kCC27ScrollDamping, kCC27ScrollResponse);
}

static void H_PageCtrlLayout(id self, SEL cmd) {
    if (oPageCtrlLayout27) ((void(*)(id, SEL))oPageCtrlLayout27)(self, cmd);
    C18ExpUpdatePageControlPill((UIView *)self, NO);
}

static void H_PageCtrlSetCur(id self, SEL cmd, NSInteger page) {
    if (oPageCtrlSetCur27) ((void(*)(id, SEL, NSInteger))oPageCtrlSetCur27)(self, cmd, page);
    C18ExpUpdatePageControlPill((UIView *)self, YES);
}

static void H_PageCtrlSetDisp(id self, SEL cmd, NSInteger page) {
    if (oPageCtrlSetDisp27) ((void(*)(id, SEL, NSInteger))oPageCtrlSetDisp27)(self, cmd, page);
    C18ExpUpdatePageControlPill((UIView *)self, YES);
}

static void H_PageCtrlSetScrub(id self, SEL cmd, BOOL scrubbing) {
    if (oPageCtrlSetScrub27) ((void(*)(id, SEL, BOOL))oPageCtrlSetScrub27)(self, cmd, scrubbing);
    C18ExpUpdatePageControlPill((UIView *)self, YES);
}

static void H_PageCtrlSetState(id self, SEL cmd, NSInteger state) {
    if (oPageCtrlSetState27) ((void(*)(id, SEL, NSInteger))oPageCtrlSetState27)(self, cmd, state);
    C18ExpUpdatePageControlPill((UIView *)self, YES);
}

static void H_PageIndSetActive(id self, SEL cmd, BOOL active) {
    if (oPageIndSetActive27) ((void(*)(id, SEL, BOOL))oPageIndSetActive27)(self, cmd, active);
    C18ExpStylePageIndicator((UIView *)self);
}

static void H_PageIndVibrant(id self, SEL cmd) {
    if (oPageIndVibrant27) ((void(*)(id, SEL))oPageIndVibrant27)(self, cmd);
    C18ExpStylePageIndicator((UIView *)self);
}

static void H_PageIndLayout(id self, SEL cmd) {
    if (oPageIndLayout27) ((void(*)(id, SEL))oPageIndLayout27)(self, cmd);
    C18ExpStylePageIndicator((UIView *)self);
}

static void H_ModHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oModHighlight27) ((void(*)(id, SEL, BOOL))oModHighlight27)(self, cmd, highlighted);
    UIView *tc = C18ExpFastIvar(self, gIvModTransform);
    C18ExpAnimateSpringPress([tc isKindOfClass:UIView.class] ? tc : (UIView *)self, highlighted, 0.92);
}

static void H_CCUIButtonHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oCCUIButtonHighlight27) ((void(*)(id, SEL, BOOL))oCCUIButtonHighlight27)(self, cmd, highlighted);
    UIView *target = C18ExpBounceTargetForView((UIView *)self);
    C18ExpAnimateSpringPress(target, highlighted, 0.92);
}

static void H_TileHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oTileHighlight27) ((void(*)(id, SEL, BOOL))oTileHighlight27)(self, cmd, highlighted);
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.92);
}

static void H_RoundHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oRoundHighlight27) ((void(*)(id, SEL, BOOL))oRoundHighlight27)(self, cmd, highlighted);
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.89);
}

static void H_FocusBtnHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oFocusBtnHighlight27) ((void(*)(id, SEL, BOOL))oFocusBtnHighlight27)(self, cmd, highlighted);
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.91);
}

static void H_AccHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oAccHighlight27) ((void(*)(id, SEL, BOOL))oAccHighlight27)(self, cmd, highlighted);
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.92);
}

static void H_PromLayout(id self, SEL cmd) {
    if (oPromLayout27) ((void(*)(id, SEL))oPromLayout27)(self, cmd);
    C18ExpStyleTopHeaderButton((UIView *)self, NO);
}

static void H_PromUpdateStyle(id self, SEL cmd) {
    if (oPromUpdateStyle27) ((void(*)(id, SEL))oPromUpdateStyle27)(self, cmd);
    C18ExpStyleTopHeaderButton((UIView *)self, NO);
}

static void H_PromSetSel(id self, SEL cmd, BOOL selected) {
    if (oPromSetSel27) ((void(*)(id, SEL, BOOL))oPromSetSel27)(self, cmd, selected);
    C18ExpAnimateSpringPress((UIView *)self, selected, 0.89);
}

static void H_GalleryTileHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oGalleryTileHighlight27) ((void(*)(id, SEL, BOOL))oGalleryTileHighlight27)(self, cmd, highlighted);
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.92);
}

static void H_MediaRouteHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oMediaRouteHighlight27) ((void(*)(id, SEL, BOOL))oMediaRouteHighlight27)(self, cmd, highlighted);
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.89);
}

static void H_EditBorderPulse(id self, SEL cmd) {
    if (oEditBorderPulse27) ((void(*)(id, SEL))oEditBorderPulse27)(self, cmd);
    C18ExpStyleEditBorder((UIView *)self);
}

static void H_EditBorderUpdate(id self, SEL cmd, CGRect bounds, CGFloat radius) {
    if (oEditBorderUpdate27) ((void(*)(id, SEL, CGRect, CGFloat))oEditBorderUpdate27)(self, cmd, bounds, radius);
    C18ExpStyleEditBorder((UIView *)self);
}

static id H_ResizeInit(id self, SEL cmd, CGFloat radius) {
    id res = oResizeInit27 ? ((id(*)(id, SEL, CGFloat))oResizeInit27)(self, cmd, radius) : self;
    C18ExpStyleResizeHandle((UIView *)res);
    return res;
}

static void H_ResizeRadius(id self, SEL cmd, CGFloat radius) {
    if (oResizeRadius27) ((void(*)(id, SEL, CGFloat))oResizeRadius27)(self, cmd, radius);
    C18ExpResizeState *rs = objc_getAssociatedObject(self, &kCC27ResizeStateKey);
    if (rs) rs.initialized = NO;
    C18ExpStyleResizeHandle((UIView *)self);
}

static void H_ResizeHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oResizeHighlight27) ((void(*)(id, SEL, BOOL))oResizeHighlight27)(self, cmd, highlighted);
    if (!NSThread.isMainThread) return;
    UIView *v = (UIView *)self;
    C18ExpStyleResizeHandle(v);
    C18ExpAnimateSpringPress(v, highlighted, 1.12);
}

static BOOL H_SliderContinue(id self, SEL cmd, UITouch *touch, UIEvent *event) {
    BOOL cont = oSliderContinue27 ? ((BOOL(*)(id, SEL, id, id))oSliderContinue27)(self, cmd, touch, event) : YES;
    if (cont && touch) {
        C18ExpApplySliderOverdrag((UIView *)self, touch);
    }
    return cont;
}

static void H_SliderEnd(id self, SEL cmd, UITouch *touch, UIEvent *event) {
    if (oSliderEnd27) ((void(*)(id, SEL, id, id))oSliderEnd27)(self, cmd, touch, event);
    C18ExpResetSliderElastic((UIView *)self, YES);
}

static void H_SliderCancel(id self, SEL cmd, UIEvent *event) {
    if (oSliderCancel27) ((void(*)(id, SEL, id))oSliderCancel27)(self, cmd, event);
    C18ExpResetSliderElastic((UIView *)self, YES);
}

static void H_SliderSetVal(id self, SEL cmd, float value) {
    if (oSliderSetVal27) ((void(*)(id, SEL, float))oSliderSetVal27)(self, cmd, value);
    if ([self isKindOfClass:UIControl.class] && ![(UIControl *)self isTracking]) {
        C18ExpSliderState *ss = objc_getAssociatedObject(self, &kCC27SliderOvershootKey);
        if (ss && ss.active) {
            C18ExpResetSliderElastic((UIView *)self, YES);
        }
    }
}

#pragma mark - Installer

#define CC27_HOOK(guard, clsObj, selObj, retEnc, argArr, hookFn, origSlot) \
    do { \
        if (!(guard) && (clsObj) && C18HookCanInstall((clsObj), (selObj), (retEnc), (argArr))) { \
            (guard) = YES; \
            MSHookMessageEx((clsObj), (selObj), (IMP)(hookFn), &(origSlot)); \
        } \
    } while (0)

static void C18ExpInstallAllHooks(void) {
    if (gExpHooksFullyInstalled) return;
    C18ExpInitCachedMetadata();

    CC27_HOOK(gH_ShellPresent, gClsShell, sel_registerName("overlayDidPresent"), "v", @[], H_ShellPresent, oShellPresent27);
    CC27_HOOK(gH_ShellSlideEnd, gClsShell, sel_registerName("slideUpPresentationEnded"), "v", @[], H_ShellSlideEnd, oShellSlideEnd27);
    CC27_HOOK(gH_ShellDismiss, gClsShell, sel_registerName("overlayDidDismiss"), "v", @[], H_ShellDismiss, oShellDismiss27);
    CC27_HOOK(gH_ShellLayout, gClsShell, @selector(layout), "v", @[], H_ShellLayout, oShellLayout27);
    CC27_HOOK(gH_ShellSetEdit, gClsShell, sel_registerName("setEditing:"), "v", @[@"B"], H_ShellSetEdit, oShellSetEdit27);
    CC27_HOOK(gH_ScrollDidScroll, gClsShell, @selector(scrollViewDidScroll:), "v", @[@"@"], H_ScrollDidScroll, oScrollDidScroll27);
    CC27_HOOK(gH_ScrollEndDecel, gClsShell, @selector(scrollViewDidEndDecelerating:), "v", @[@"@"], H_ScrollEndDecel, oScrollEndDecel27);
    CC27_HOOK(gH_ScrollEndDrag, gClsShell, @selector(scrollViewDidEndDragging:willDecelerate:), "v", (@[@"@", @"B"]), H_ScrollEndDrag, oScrollEndDrag27);
    CC27_HOOK(gH_PageCtrlDidChange, gClsShell, sel_registerName("_pageControlDidChange:"), "v", @[@"@"], H_PageCtrlDidChange, oPageCtrlDidChange27);

    CC27_HOOK(gH_PageCtrlLayout, gClsPageCtrl, @selector(layoutSubviews), "v", @[], H_PageCtrlLayout, oPageCtrlLayout27);
    CC27_HOOK(gH_PageCtrlSetCur, gClsPageCtrl, sel_registerName("setCurrentPage:"), "v", @[@"q"], H_PageCtrlSetCur, oPageCtrlSetCur27);
    CC27_HOOK(gH_PageCtrlSetDisp, gClsPageCtrl, sel_registerName("_setDisplayedPage:"), "v", @[@"q"], H_PageCtrlSetDisp, oPageCtrlSetDisp27);
    CC27_HOOK(gH_PageCtrlSetScrub, gClsPageCtrl, sel_registerName("_setScrubbing:"), "v", @[@"B"], H_PageCtrlSetScrub, oPageCtrlSetScrub27);
    CC27_HOOK(gH_PageCtrlSetState, gClsPageCtrl, sel_registerName("setInteractionState:"), "v", @[@"q"], H_PageCtrlSetState, oPageCtrlSetState27);

    CC27_HOOK(gH_PageIndSetActive, gClsPageInd, sel_registerName("setActive:"), "v", @[@"B"], H_PageIndSetActive, oPageIndSetActive27);
    CC27_HOOK(gH_PageIndVibrant, gClsPageInd, sel_registerName("_updateVibrantColorMatrix"), "v", @[], H_PageIndVibrant, oPageIndVibrant27);
    CC27_HOOK(gH_PageIndLayout, gClsPageInd, @selector(layoutSubviews), "v", @[], H_PageIndLayout, oPageIndLayout27);

    CC27_HOOK(gH_ModHighlight, gClsModView, @selector(setHighlighted:), "v", @[@"B"], H_ModHighlight, oModHighlight27);
    CC27_HOOK(gH_CCUIButtonHighlight, gClsCCUIButton, @selector(setHighlighted:), "v", @[@"B"], H_CCUIButtonHighlight, oCCUIButtonHighlight27);
    if (gClsCCUIButton) {
        C18Symbols27InstallButtonGlyphGuard();
    }
    CC27_HOOK(gH_TileHighlight, gClsTile, @selector(setHighlighted:), "v", @[@"B"], H_TileHighlight, oTileHighlight27);
    CC27_HOOK(gH_RoundHighlight, gClsRound, @selector(setHighlighted:), "v", @[@"B"], H_RoundHighlight, oRoundHighlight27);
    CC27_HOOK(gH_FocusBtnHighlight, gClsFocusBtn, @selector(setHighlighted:), "v", @[@"B"], H_FocusBtnHighlight, oFocusBtnHighlight27);
    CC27_HOOK(gH_AccHighlight, gClsAcc, @selector(setHighlighted:), "v", @[@"B"], H_AccHighlight, oAccHighlight27);
    CC27_HOOK(gH_PromLayout, gClsProm, @selector(layoutSubviews), "v", @[], H_PromLayout, oPromLayout27);
    CC27_HOOK(gH_PromUpdateStyle, gClsProm, sel_registerName("_updateStyle"), "v", @[], H_PromUpdateStyle, oPromUpdateStyle27);
    CC27_HOOK(gH_PromSetSel, gClsProm, @selector(setSelected:), "v", @[@"B"], H_PromSetSel, oPromSetSel27);
    CC27_HOOK(gH_GalleryTileHighlight, gClsGalleryTile, sel_registerName("_setHighlighted:"), "v", @[@"B"], H_GalleryTileHighlight, oGalleryTileHighlight27);
    CC27_HOOK(gH_MediaRouteHighlight, gClsMediaRoute, @selector(setHighlighted:), "v", @[@"B"], H_MediaRouteHighlight, oMediaRouteHighlight27);

    CC27_HOOK(gH_EditBorderPulse, gClsEditBorder, sel_registerName("_addPulse"), "v", @[], H_EditBorderPulse, oEditBorderPulse27);
    CC27_HOOK(gH_EditBorderUpdate, gClsEditBorder, sel_registerName("updateModuleBounds:cornerRadius:"), "v", (@[@"{CGRect={CGPoint=dd}{CGSize=dd}}", @"d"]), H_EditBorderUpdate, oEditBorderUpdate27);

    CC27_HOOK(gH_ResizeInit, gClsResize, sel_registerName("initWithIconCornerRadius:"), "@", @[@"d"], H_ResizeInit, oResizeInit27);
    CC27_HOOK(gH_ResizeRadius, gClsResize, sel_registerName("setIconCornerRadius:"), "v", @[@"d"], H_ResizeRadius, oResizeRadius27);
    CC27_HOOK(gH_ResizeHighlight, gClsResize, @selector(setHighlighted:), "v", @[@"B"], H_ResizeHighlight, oResizeHighlight27);

    CC27_HOOK(gH_SliderContinue, gClsSlider, @selector(continueTrackingWithTouch:withEvent:), "B", (@[@"@", @"@"]), H_SliderContinue, oSliderContinue27);
    CC27_HOOK(gH_SliderEnd, gClsSlider, @selector(endTrackingWithTouch:withEvent:), "v", (@[@"@", @"@"]), H_SliderEnd, oSliderEnd27);
    CC27_HOOK(gH_SliderCancel, gClsSlider, @selector(cancelTrackingWithEvent:), "v", @[@"@"], H_SliderCancel, oSliderCancel27);
    CC27_HOOK(gH_SliderSetVal, gClsSlider, sel_registerName("setValue:"), "v", @[@"f"], H_SliderSetVal, oSliderSetVal27);

    if (gClsShell && gClsPageCtrl && gClsTile && gClsSlider) {
        gExpHooksFullyInstalled = YES;
        return;
    }
    if (!gExpRetryScheduled && gExpRetryCount++ < 120) {
        gExpRetryScheduled = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            gExpRetryScheduled = NO;
            C18ExpInstallAllHooks();
        });
    }
}

void C18IOS27ExperienceInstall(void) {
    if (NSThread.isMainThread) {
        C18ExpInstallAllHooks();
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{ C18ExpInstallAllHooks(); });
    }
}
