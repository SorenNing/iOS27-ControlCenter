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

// =============================================================================
// Exact iOS 27.3 (24C5058a / iPhone16,2) ControlCenterUI Physics Constants
// Disassembled directly from:
//   - CCUIInvokeSettings       -setDefaultValues @ 0x229d22d10
//   - CCUIFluidPagingSettings  -setDefaultValues @ 0x229d25900
//   - CCUIStretchApplier       -evaluateBaseStretch / -applyStretchTo: @ 0x229d53484..0x229d53e08
//   - CCUIEditingSettings      -setDefaultValues @ 0x229d076f8
// =============================================================================
static const CGFloat kCC27ScrollDamping = 0.70;
static const CGFloat kCC27ScrollResponse = 0.40;
static const CGFloat kCC27ScrollTrackDamping = 1.00;
static const CGFloat kCC27ScrollTrackResponse = 0.10;

static const CGFloat kCC27SettlingDamping = 0.80;
static const CGFloat kCC27SettlingResponse = 0.50;
static const CGFloat kCC27SettlingRetargetImpulse = 0.04;

static const CGFloat kCC27StretchDamping = 0.75;
static const CGFloat kCC27StretchResponse = 0.35;

static const CGFloat kCC27SpreadDamping = 0.80;
static const CGFloat kCC27SpreadResponse = 0.35;

static const CGFloat kCC27OverscrollRubberDamping = 0.50;
static const CGFloat kCC27OverscrollRubberResponse = 0.44;
static const CGFloat kCC27OverscrollSettleDamping = 0.80;
static const CGFloat kCC27OverscrollSettleResponse = 0.55;
static const CGFloat kCC27OverscrollDampingAdjust = 0.30;
static const CGFloat kCC27OverscrollResponseAdjust = 0.20;
static const CGFloat kCC27OverscrollRubberDistPortrait = 184.0;
static const CGFloat kCC27OverscrollRubberDistLandscape = 24.0;

static const CGFloat kCC27VelocityForMaxStretch = 1000.0;
static const CGFloat kCC27VelocityForMaxSpread = 1000.0;
static const CGFloat kCC27MaxOverscrollScaleModules = 0.05;
static const CGFloat kCC27MaxVelScaleScalarModules = 0.05;
static const CGFloat kCC27VelocityQuantum = 0.01;
static const CGFloat kCC27MaxVelSpreadDist = 5.0;
static const CGFloat kCC27MaxOverscrollSpreadDist = 15.0;

static const uint32_t kCC27HighFrameRateReason = 0x1f0001u;

static const CGFloat kCC27EditPulseWidth = 3.0;
static const CGFloat kCC27EditPulseDuration = 0.70;
static const CGFloat kCC27EditPulseMinAlpha = 0.08;

static char kCC27GrayPillKey;
static char kCC27PillStateKey;
static char kCC27HeaderGrayKey;
static char kCC27HeaderStateKey;
static char kCC27ResizeRimKey;
static char kCC27ResizeStateKey;
static char kCC27StretchStateKey;
static char kCC27ModuleStretchedKey;

static BOOL gExpHooksFullyInstalled = NO;
static BOOL gExpRetryScheduled = NO;
static int gExpRetryCount = 0;

// Cached classes (resolved once at install; zero objc_getClass in hot paths)
static Class gClsShell;
static Class gClsPageCtrl;
static Class gClsPageInd;
static Class gClsModView;
static Class gClsCCUIButton;
static Class gClsProm;
static Class gClsEditBorder;
static Class gClsResize;
static Class gClsFluidBehavior;

// Cached Ivar handles (O(1) object_getIvar)
static Ivar gIvShellScroll;
static Ivar gIvShellPageViews;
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
static SEL gSelIsActive;
static SEL gSelImageView;
static SEL gSelIndicatorViews;
static SEL gSelIsScrubbing;
static SEL gSelHighlighted;
static SEL gSelIsEditing;
static SEL gSelIsExpanded;
static SEL gSelPresentationProgress;
static SEL gSelAnimateSpringBehavior;

// Cached reusable SBFFluidBehaviorSettings instances (zero per-frame allocations)
static id gBehaviorScroll;
static id gBehaviorScrollSettle;
static id gBehaviorStretch;
static id gBehaviorSpread;
static id gBehaviorOverscrollRubber;
static id gBehaviorOverscrollSettle;

// Hook installation guards (strict one-time protection)
static BOOL gH_ShellLayout, gH_ShellDismiss, gH_ShellSetEdit, gH_ShellAddAnimBatch;
static BOOL gH_ScrollDidScroll, gH_ScrollEndDrag, gH_ScrollEndDecel;
static BOOL gH_PageCtrlLayout, gH_PageCtrlSetCur, gH_PageCtrlSetDisp, gH_PageCtrlSetScrub, gH_PageCtrlSetState;
static BOOL gH_PageIndSetActive, gH_PageIndVibrant, gH_PageIndLayout;
static BOOL gH_PromLayout, gH_PromUpdateStyle;
static BOOL gH_EditBorderPulse, gH_EditBorderUpdate;
static BOOL gH_ResizeInit, gH_ResizeRadius, gH_ResizeHighlight;

// Original IMP slots
static IMP oShellLayout27, oShellDismiss27, oShellSetEdit27, oShellAddAnimBatch27;
static IMP oScrollDidScroll27, oScrollEndDrag27, oScrollEndDecel27;
static IMP oPageCtrlLayout27, oPageCtrlSetCur27, oPageCtrlSetDisp27, oPageCtrlSetScrub27, oPageCtrlSetState27;
static IMP oPageIndSetActive27, oPageIndVibrant27, oPageIndLayout27;
static IMP oPromLayout27, oPromUpdateStyle27;
static IMP oEditBorderPulse27, oEditBorderUpdate27;
static IMP oResizeInit27, oResizeRadius27, oResizeHighlight27;

typedef struct {
    CGFloat scaleX;
    CGFloat scaleY;
    CGFloat transY;
} C18Exp27StretchResult;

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

@interface C18Exp27StretchState : NSObject
@property (nonatomic) CGFloat lastOffsetY;
@property (nonatomic) CFTimeInterval lastTime;
@property (nonatomic) CGFloat velStretch;
@property (nonatomic) CGFloat velSpread;
@property (nonatomic) CGFloat overscrollStretch;
@property (nonatomic) CGFloat overscrollSpread;
@property (nonatomic) BOOL hasActiveTransform;
@property (nonatomic) BOOL hasSample;
@end
@implementation C18Exp27StretchState
@end

// Forward declarations for ALL static helpers (strict C99 rule)
static Ivar C18ExpResolveObjIvar(Class cls, const char *name);
static id C18ExpFastIvar(id obj, Ivar iv);
static void C18ExpInitCachedMetadata(void);
static BOOL C18ExpIsDark(UIView *view);
static CGFloat C18ExpClamp(CGFloat v, CGFloat lo, CGFloat hi);
static CGFloat C18ExpQuantize(CGFloat v, CGFloat quantum);
static CGFloat C18ExpRubberbandNorm(CGFloat excess, CGFloat distance);
static C18Exp27StretchResult C18ExpEvalStretch27(CGFloat velStretch, CGFloat velSpread,
                                                 CGFloat overscrollStretch, CGFloat overscrollSpread,
                                                 CGFloat moduleRelPos);
static id C18ExpBuildFluidBehavior(CGFloat damping, CGFloat response,
                                   CGFloat trackDamping, CGFloat trackResponse,
                                   CGFloat retargetImpulse);
static void C18ExpEnsureBehaviors(void);
static void C18ExpRunFluidAnimation(id behavior, BOOL tracking, dispatch_block_t animations);
static C18Exp27StretchState *C18ExpStretchStateForShell(id shell, BOOL create);
static void C18ExpApplyStretchToShell(id shell, id behavior, BOOL tracking);
static void C18ExpResetStretchForShell(id shell, BOOL animated, CGFloat overscrollRatio);
static void C18ExpUpdateScrollElastic27(id shell, UIScrollView *sv);
static void C18ExpUpdateInvokeOverscroll27(id shell, id stateObj);
static void C18ExpStyleTopHeaderButton(UIView *button);
static void C18ExpSyncTopHeaderButtons(id shell);
static void C18ExpStylePageIndicator(UIView *indicator);
static void C18ExpUpdatePageControlPill(UIView *pageControl, BOOL animated);
static void C18ExpStyleEditBorder(UIView *borderView);
static void C18ExpStyleResizeHandle(UIView *handle);
static void H_ShellLayout(id self, SEL cmd);
static void H_ShellDismiss(id self, SEL cmd);
static void H_ShellSetEdit(id self, SEL cmd, BOOL editing);
static void H_ShellAddAnimBatch(id self, SEL cmd, id batch, id state);
static void H_ScrollDidScroll(id self, SEL cmd, UIScrollView *sv);
static void H_ScrollEndDrag(id self, SEL cmd, UIScrollView *sv, BOOL decelerate);
static void H_ScrollEndDecel(id self, SEL cmd, UIScrollView *sv);
static void H_PageCtrlLayout(id self, SEL cmd);
static void H_PageCtrlSetCur(id self, SEL cmd, NSInteger page);
static void H_PageCtrlSetDisp(id self, SEL cmd, NSInteger page);
static void H_PageCtrlSetScrub(id self, SEL cmd, BOOL scrubbing);
static void H_PageCtrlSetState(id self, SEL cmd, NSInteger state);
static void H_PageIndSetActive(id self, SEL cmd, BOOL active);
static void H_PageIndVibrant(id self, SEL cmd);
static void H_PageIndLayout(id self, SEL cmd);
static void H_PromLayout(id self, SEL cmd);
static void H_PromUpdateStyle(id self, SEL cmd);
static void H_EditBorderPulse(id self, SEL cmd);
static void H_EditBorderUpdate(id self, SEL cmd, CGRect bounds, CGFloat radius);
static id H_ResizeInit(id self, SEL cmd, CGFloat radius);
static void H_ResizeRadius(id self, SEL cmd, CGFloat radius);
static void H_ResizeHighlight(id self, SEL cmd, BOOL highlighted);
static void C18ExpInstallAllHooks(void);

#pragma mark - Cached Runtime Metadata & Pure 27.3 Math

static Ivar C18ExpResolveObjIvar(Class cls, const char *name) {
    if (!cls || !name) return NULL;
    Ivar iv = class_getInstanceVariable(cls, name);
    if (!iv) return NULL;
    const char *enc = ivar_getTypeEncoding(iv);
    return (enc && enc[0] == '@' && enc[1] != '?') ? iv : NULL;
}

static id C18ExpFastIvar(id obj, Ivar iv) {
    if (!obj || !iv) return nil;
    return object_getIvar(obj, iv);
}

static void C18ExpInitCachedMetadata(void) {
    if (!gSelIsActive) gSelIsActive = sel_registerName("isActive");
    if (!gSelImageView) gSelImageView = @selector(imageView);
    if (!gSelIndicatorViews) gSelIndicatorViews = sel_registerName("indicatorViews");
    if (!gSelIsScrubbing) gSelIsScrubbing = sel_registerName("isScrubbing");
    // C18ResizeHandle exposes getter `-highlighted` (verified @ 0x6e224).
    if (!gSelHighlighted) gSelHighlighted = sel_registerName("highlighted");
    if (!gSelIsEditing) gSelIsEditing = sel_registerName("isEditing");
    if (!gSelIsExpanded) gSelIsExpanded = sel_registerName("isExpanded");
    if (!gSelPresentationProgress) gSelPresentationProgress = sel_registerName("presentationProgress");
    if (!gSelAnimateSpringBehavior) {
        gSelAnimateSpringBehavior = sel_registerName("_animateUsingSpringBehavior:tracking:animations:completion:");
    }

    if (!gClsShell) gClsShell = objc_getClass("C18Shell");
    if (!gClsPageCtrl) gClsPageCtrl = objc_getClass("C18PageControl");
    if (!gClsPageInd) gClsPageInd = objc_getClass("C18PageIndicatorView");
    if (!gClsModView) gClsModView = objc_getClass("C18ModuleView");
    if (!gClsCCUIButton) gClsCCUIButton = objc_getClass("CCUIButtonModuleView");
    if (!gClsProm) gClsProm = objc_getClass("C18ProminentButton");
    if (!gClsEditBorder) gClsEditBorder = objc_getClass("C18EditBorderView");
    if (!gClsResize) gClsResize = objc_getClass("C18ResizeHandle");
    if (!gClsFluidBehavior) gClsFluidBehavior = objc_getClass("SBFFluidBehaviorSettings");

    if (gClsShell && !gIvShellPlus) {
        gIvShellScroll = C18ExpResolveObjIvar(gClsShell, "_scroll");
        gIvShellPageViews = C18ExpResolveObjIvar(gClsShell, "_pageViews");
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

static CGFloat C18ExpClamp(CGFloat v, CGFloat lo, CGFloat hi) {
    if (!isfinite(v)) return lo;
    return v < lo ? lo : (v > hi ? hi : v);
}

static CGFloat C18ExpQuantize(CGFloat v, CGFloat quantum) {
    if (!isfinite(v) || !isfinite(quantum) || quantum <= 1e-6) return v;
    return round(v / quantum) * quantum;
}

static CGFloat C18ExpRubberbandNorm(CGFloat excess, CGFloat distance) {
    if (!isfinite(excess) || fabs(excess) < 0.01 || distance <= 0.1) return 0.0;
    CGFloat sign = excess < 0.0 ? -1.0 : 1.0;
    CGFloat a = fabs(excess);
    // Exact Apple rubberband formula: (1 - 1 / (|x| * 0.55 / d + 1)), normalized in [-1, 1].
    return sign * (1.0 - (1.0 / ((a * 0.55 / distance) + 1.0)));
}

// Exact port of iOS 27.3 CCUIStretchApplier (0x229d53690..0x229d53dd0):
//   - Primary axis = vertical (axis == 1)
//   - Base scaling (overscroll) and scalar scaling (velocity) apply opposite signs
//     to cross axis (fnmul -> area-preserving rubbery squash & stretch)
//   - scaleX = (1 + clampedBaseX) * (1 + clampedScalarX)
//   - scaleY = (1 + clampedBaseY) * (1 + clampedScalarY)
//   - transY = clamp(velSpread * 5.0 + overscrollSpread * 15.0, -15.0, 15.0) * moduleRelPos
static C18Exp27StretchResult C18ExpEvalStretch27(CGFloat velStretch, CGFloat velSpread,
                                                 CGFloat overscrollStretch, CGFloat overscrollSpread,
                                                 CGFloat moduleRelPos) {
    CGFloat bY = C18ExpClamp(overscrollStretch * kCC27MaxOverscrollScaleModules,
                             -kCC27MaxOverscrollScaleModules, kCC27MaxOverscrollScaleModules);
    CGFloat bX = -bY;
    CGFloat sY = C18ExpClamp(velStretch * kCC27MaxVelScaleScalarModules,
                             -kCC27MaxVelScaleScalarModules, kCC27MaxVelScaleScalarModules);
    CGFloat sX = -sY;
    CGFloat spread = C18ExpClamp(velSpread * kCC27MaxVelSpreadDist +
                                 overscrollSpread * kCC27MaxOverscrollSpreadDist,
                                 -kCC27MaxOverscrollSpreadDist, kCC27MaxOverscrollSpreadDist);
    C18Exp27StretchResult r;
    r.scaleX = (1.0 + bX) * (1.0 + sX);
    r.scaleY = (1.0 + bY) * (1.0 + sY);
    r.transY = spread * C18ExpClamp(moduleRelPos, -1.0, 1.0);
    return r;
}

#pragma mark - Real Apple SBFFluidBehaviorSettings Engine (120Hz Retargetable Springs)

static id C18ExpBuildFluidBehavior(CGFloat damping, CGFloat response,
                                   CGFloat trackDamping, CGFloat trackResponse,
                                   CGFloat retargetImpulse) {
    if (!gClsFluidBehavior) return nil;
    id settings = [[gClsFluidBehavior alloc] init];
    if (!settings) return nil;
    SEL sDef = sel_registerName("setDefaultValues");
    if ([settings respondsToSelector:sDef]) {
        ((void(*)(id, SEL))objc_msgSend)(settings, sDef);
    }
    SEL sType = sel_registerName("setBehaviorType:");
    if ([settings respondsToSelector:sType]) {
        ((void(*)(id, SEL, NSInteger))objc_msgSend)(settings, sType, 2);
    }
    SEL sDamp = sel_registerName("setDampingRatio:");
    if ([settings respondsToSelector:sDamp]) {
        ((void(*)(id, SEL, double))objc_msgSend)(settings, sDamp, (double)damping);
    }
    SEL sResp = sel_registerName("setResponse:");
    if ([settings respondsToSelector:sResp]) {
        ((void(*)(id, SEL, double))objc_msgSend)(settings, sResp, (double)response);
    }
    if (trackDamping > 0.0) {
        SEL sTD = sel_registerName("setTrackingDampingRatio:");
        if ([settings respondsToSelector:sTD]) {
            ((void(*)(id, SEL, double))objc_msgSend)(settings, sTD, (double)trackDamping);
        }
    }
    if (trackResponse > 0.0) {
        SEL sTR = sel_registerName("setTrackingResponse:");
        if ([settings respondsToSelector:sTR]) {
            ((void(*)(id, SEL, double))objc_msgSend)(settings, sTR, (double)trackResponse);
        }
    }
    if (retargetImpulse > 0.0) {
        SEL sRI = sel_registerName("setRetargetImpulse:");
        if ([settings respondsToSelector:sRI]) {
            ((void(*)(id, SEL, double))objc_msgSend)(settings, sRI, (double)retargetImpulse);
        }
    }
    if (@available(iOS 15.0, *)) {
        SEL sFRR = sel_registerName("setFrameRateRange:highFrameRateReason:");
        if ([settings respondsToSelector:sFRR]) {
            CAFrameRateRange range = CAFrameRateRangeMake(80.0f, 120.0f, 120.0f);
            ((void(*)(id, SEL, CAFrameRateRange, uint32_t))objc_msgSend)(settings, sFRR, range, kCC27HighFrameRateReason);
        }
    }
    return settings;
}

static void C18ExpEnsureBehaviors(void) {
    if (gBehaviorStretch || !gClsFluidBehavior) return;
    gBehaviorScroll = C18ExpBuildFluidBehavior(kCC27ScrollDamping, kCC27ScrollResponse,
                                               kCC27ScrollTrackDamping, kCC27ScrollTrackResponse, 0.0);
    gBehaviorScrollSettle = C18ExpBuildFluidBehavior(kCC27SettlingDamping, kCC27SettlingResponse,
                                                     0.0, 0.0, kCC27SettlingRetargetImpulse);
    gBehaviorStretch = C18ExpBuildFluidBehavior(kCC27StretchDamping, kCC27StretchResponse,
                                                0.0, 0.0, 0.0);
    gBehaviorSpread = C18ExpBuildFluidBehavior(kCC27SpreadDamping, kCC27SpreadResponse,
                                               0.0, 0.0, 0.0);
    gBehaviorOverscrollRubber = C18ExpBuildFluidBehavior(kCC27OverscrollRubberDamping, kCC27OverscrollRubberResponse,
                                                         0.0, 0.0, 0.0);
    gBehaviorOverscrollSettle = C18ExpBuildFluidBehavior(kCC27OverscrollSettleDamping, kCC27OverscrollSettleResponse,
                                                         0.0, 0.0, kCC27SettlingRetargetImpulse);
}

static void C18ExpRunFluidAnimation(id behavior, BOOL tracking, dispatch_block_t animations) {
    if (!animations) return;
    if (behavior && gSelAnimateSpringBehavior && [UIView respondsToSelector:gSelAnimateSpringBehavior]) {
        ((void(*)(Class, SEL, id, BOOL, dispatch_block_t, void(^)(BOOL, BOOL)))objc_msgSend)(
            UIView.class, gSelAnimateSpringBehavior, behavior, tracking, animations, nil);
        return;
    }
    [UIView animateWithDuration:0.35
                          delay:0.0
         usingSpringWithDamping:kCC27StretchDamping
          initialSpringVelocity:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:animations
                     completion:nil];
}

#pragma mark - Authentic 27.3 Fluid Paging & Invoke Overscroll Stretch Applier

static C18Exp27StretchState *C18ExpStretchStateForShell(id shell, BOOL create) {
    if (!shell) return nil;
    C18Exp27StretchState *st = objc_getAssociatedObject(shell, &kCC27StretchStateKey);
    if (!st && create) {
        st = [C18Exp27StretchState new];
        objc_setAssociatedObject(shell, &kCC27StretchStateKey, st, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return st;
}

static void C18ExpApplyStretchToShell(id shell, id behavior, BOOL tracking) {
    if (!NSThread.isMainThread || !shell) return;
    if (C18FiveBool(shell, gSelIsEditing) || C18FiveBool(shell, gSelIsExpanded)) {
        C18ExpResetStretchForShell(shell, NO, 0.0);
        return;
    }
    C18Exp27StretchState *st = C18ExpStretchStateForShell(shell, NO);
    if (!st) return;

    NSArray *pages = C18ExpFastIvar(shell, gIvShellPageViews);
    UIScrollView *sv = C18ExpFastIvar(shell, gIvShellScroll);
    if (![pages isKindOfClass:NSArray.class] || !pages.count) return;

    BOOL isZero = (fabs(st.velStretch) < 1e-4 && fabs(st.velSpread) < 1e-4 &&
                   fabs(st.overscrollStretch) < 1e-4 && fabs(st.overscrollSpread) < 1e-4);
    if (isZero && !st.hasActiveTransform) return;

    CGRect visRect = [sv isKindOfClass:UIScrollView.class]
        ? CGRectInset(sv.bounds, 0.0, -sv.bounds.size.height * 0.25)
        : CGRectZero;
    CGFloat midY = [sv isKindOfClass:UIScrollView.class] ? CGRectGetMidY(sv.bounds) : 0.0;
    CGFloat halfH = [sv isKindOfClass:UIScrollView.class] ? MAX(sv.bounds.size.height * 0.5, 1.0) : 400.0;

    CGFloat vs = st.velStretch;
    CGFloat vsp = st.velSpread;
    CGFloat os = st.overscrollStretch;
    CGFloat osp = st.overscrollSpread;
    st.hasActiveTransform = !isZero;

    dispatch_block_t applyBlock = ^{
        for (UIView *pageView in pages) {
            if (![pageView isKindOfClass:UIView.class] || pageView.hidden) continue;
            if (!isZero && !CGRectIsEmpty(visRect) && !CGRectIntersectsRect(pageView.frame, visRect)) continue;
            CGFloat pageY = pageView.frame.origin.y;
            for (UIView *sub in pageView.subviews) {
                if (!sub || sub.hidden) continue;
                UIView *tc = (gClsModView && [sub isKindOfClass:gClsModView]) ? C18ExpFastIvar(sub, gIvModTransform) : nil;
                UIView *target = [tc isKindOfClass:UIView.class] ? tc : sub;
                if (isZero) {
                    if (objc_getAssociatedObject(target, &kCC27ModuleStretchedKey) != nil) {
                        objc_setAssociatedObject(target, &kCC27ModuleStretchedKey, nil, OBJC_ASSOCIATION_ASSIGN);
                        target.transform = CGAffineTransformIdentity;
                    }
                } else {
                    CGFloat relPos = C18ExpClamp(((CGRectGetMidY(sub.frame) + pageY) - midY) / halfH, -1.0, 1.0);
                    C18Exp27StretchResult sr = C18ExpEvalStretch27(vs, vsp, os, osp, relPos);
                    CGAffineTransform xform = CGAffineTransformMakeScale(sr.scaleX, sr.scaleY);
                    if (fabs(sr.transY) > 0.01) {
                        xform = CGAffineTransformConcat(xform, CGAffineTransformMakeTranslation(0.0, sr.transY));
                    }
                    target.transform = xform;
                    objc_setAssociatedObject(target, &kCC27ModuleStretchedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
            }
        }
    };

    if (behavior) {
        C18ExpRunFluidAnimation(behavior, tracking, applyBlock);
    } else {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        applyBlock();
        [CATransaction commit];
    }
}

static void C18ExpResetStretchForShell(id shell, BOOL animated, CGFloat overscrollRatio) {
    if (!NSThread.isMainThread || !shell) return;
    C18Exp27StretchState *st = C18ExpStretchStateForShell(shell, NO);
    if (!st) return;
    BOOL hadActive = st.hasActiveTransform ||
                     fabs(st.velStretch) > 1e-4 || fabs(st.velSpread) > 1e-4 ||
                     fabs(st.overscrollStretch) > 1e-4 || fabs(st.overscrollSpread) > 1e-4;
    st.velStretch = 0.0;
    st.velSpread = 0.0;
    st.overscrollStretch = 0.0;
    st.overscrollSpread = 0.0;
    st.hasSample = NO;
    if (!hadActive) return;

    if (!animated) {
        C18ExpApplyStretchToShell(shell, nil, NO);
        return;
    }
    C18ExpEnsureBehaviors();
    id settleBehavior = gBehaviorScrollSettle ?: gBehaviorStretch;
    if (overscrollRatio > 0.01) {
        CGFloat r = C18ExpClamp(overscrollRatio, 0.0, 1.0);
        // Exact CCUIInvokeSettings overscroll settling adjustment
        CGFloat damp = C18ExpClamp(kCC27OverscrollSettleDamping + r * kCC27OverscrollDampingAdjust, 0.50, 1.0);
        CGFloat resp = C18ExpClamp(kCC27OverscrollSettleResponse + r * kCC27OverscrollResponseAdjust, 0.25, 0.90);
        settleBehavior = C18ExpBuildFluidBehavior(damp, resp, 0.0, 0.0, kCC27SettlingRetargetImpulse) ?: gBehaviorOverscrollSettle;
    }
    C18ExpApplyStretchToShell(shell, settleBehavior, NO);
}

static void C18ExpUpdateScrollElastic27(id shell, UIScrollView *sv) {
    if (!NSThread.isMainThread || !shell || ![sv isKindOfClass:UIScrollView.class]) return;
    UIScrollView *shellScroll = C18ExpFastIvar(shell, gIvShellScroll);
    if (shellScroll && sv != shellScroll) return;
    if (C18FiveBool(shell, gSelIsEditing) || C18FiveBool(shell, gSelIsExpanded)) {
        C18ExpResetStretchForShell(shell, NO, 0.0);
        return;
    }

    C18Exp27StretchState *st = C18ExpStretchStateForShell(shell, YES);
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat offsetY = sv.contentOffset.y;
    CGFloat velY = 0.0;
    if (st.hasSample) {
        CFTimeInterval dt = now - st.lastTime;
        if (dt > 0.001 && dt < 0.20) {
            velY = (offsetY - st.lastOffsetY) / (CGFloat)dt;
        }
    }
    st.lastOffsetY = offsetY;
    st.lastTime = now;
    st.hasSample = YES;

    // 1. Exact 27.3 IconListFolderView velocity stretch & spread (0x229d96b18..0x229d96e38)
    CGFloat rawVelStretch = C18ExpClamp(fabs(velY) / kCC27VelocityForMaxStretch, 0.0, 1.0);
    CGFloat qVelStretch = C18ExpQuantize(rawVelStretch, kCC27VelocityQuantum);

    // Active both while dragging (interactive) and while settling (decelerating)
    BOOL applySpread = (sv.isDragging || sv.isTracking || sv.isDecelerating);
    CGFloat rawVelSpread = applySpread ? C18ExpClamp(velY / kCC27VelocityForMaxSpread, -1.0, 1.0) : 0.0;
    CGFloat qVelSpread = C18ExpQuantize(rawVelSpread, kCC27VelocityQuantum);

    // 2. Exact 27.3 CCUIInvokeSettings boundary overscroll rubberband
    CGFloat minY = -sv.adjustedContentInset.top;
    CGFloat maxY = MAX(minY, sv.contentSize.height - sv.bounds.size.height + sv.adjustedContentInset.bottom);
    CGFloat overscroll = 0.0;
    if (offsetY < minY) overscroll = offsetY - minY;
    else if (offsetY > maxY) overscroll = offsetY - maxY;

    BOOL isLandscape = (sv.bounds.size.width > sv.bounds.size.height);
    CGFloat rubDist = isLandscape ? kCC27OverscrollRubberDistLandscape : kCC27OverscrollRubberDistPortrait;
    CGFloat rubNorm = C18ExpRubberbandNorm(overscroll, rubDist);
    CGFloat qOverStretch = C18ExpQuantize(fabs(rubNorm), kCC27VelocityQuantum);
    CGFloat qOverSpread = C18ExpQuantize(-rubNorm, kCC27VelocityQuantum);

    BOOL stretchChanged = (fabs(qVelStretch - st.velStretch) >= 1e-4);
    BOOL spreadChanged = (fabs(qVelSpread - st.velSpread) >= 1e-4);
    BOOL overChanged = (fabs(qOverStretch - st.overscrollStretch) >= 1e-4 ||
                        fabs(qOverSpread - st.overscrollSpread) >= 1e-4);
    if (!stretchChanged && !spreadChanged && !overChanged) return;

    st.velStretch = qVelStretch;
    st.velSpread = qVelSpread;
    st.overscrollStretch = qOverStretch;
    st.overscrollSpread = qOverSpread;

    C18ExpEnsureBehaviors();
    id behavior = overChanged ? gBehaviorOverscrollRubber : (stretchChanged ? gBehaviorStretch : gBehaviorSpread);
    C18ExpApplyStretchToShell(shell, behavior, NO);
}

static void C18ExpUpdateInvokeOverscroll27(id shell, id stateObj) {
    if (!NSThread.isMainThread || !shell || !stateObj) return;
    if (C18FiveBool(shell, gSelIsEditing) || C18FiveBool(shell, gSelIsExpanded)) return;
    if (![stateObj respondsToSelector:gSelPresentationProgress]) return;

    double progress = ((double(*)(id, SEL))objc_msgSend)(stateObj, gSelPresentationProgress);
    if (!isfinite(progress)) return;

    C18Exp27StretchState *st = C18ExpStretchStateForShell(shell, (progress > 1.002));
    if (!st) return;

    if (progress <= 1.002) {
        if (fabs(st.overscrollStretch) > 1e-4 || fabs(st.overscrollSpread) > 1e-4) {
            CGFloat prevRatio = st.overscrollStretch;
            st.overscrollStretch = 0.0;
            st.overscrollSpread = 0.0;
            C18ExpResetStretchForShell(shell, YES, prevRatio);
        }
        return;
    }

    UIScrollView *sv = C18ExpFastIvar(shell, gIvShellScroll);
    BOOL isLandscape = ([sv isKindOfClass:UIScrollView.class] && sv.bounds.size.width > sv.bounds.size.height);
    CGFloat rubDist = isLandscape ? kCC27OverscrollRubberDistLandscape : kCC27OverscrollRubberDistPortrait;
    CGFloat excessPt = (CGFloat)(progress - 1.0) * rubDist * 2.0;
    CGFloat rubNorm = C18ExpRubberbandNorm(excessPt, rubDist);
    CGFloat qOver = C18ExpQuantize(fabs(rubNorm), kCC27VelocityQuantum);

    if (fabs(qOver - st.overscrollStretch) < 1e-4 && fabs(qOver - st.overscrollSpread) < 1e-4) return;
    st.overscrollStretch = qOver;
    st.overscrollSpread = qOver;
    C18ExpEnsureBehaviors();
    C18ExpApplyStretchToShell(shell, gBehaviorOverscrollRubber, NO);
}

#pragma mark - Top Header '+' & Power Neutral Gray Discs (Zero Blur, Zero White Ring)

static void C18ExpStyleTopHeaderButton(UIView *button) {
    if (!NSThread.isMainThread || ![button isKindOfClass:UIView.class]) return;
    CGRect b = button.bounds;
    if (b.size.width < 12.0 || b.size.height < 12.0 || b.size.width > 64.0 || b.size.height > 64.0) return;

    BOOL dark = C18ExpIsDark(button);
    C18ExpHeaderState *hs = objc_getAssociatedObject(button, &kCC27HeaderStateKey);
    UIView *disc = objc_getAssociatedObject(button, &kCC27HeaderGrayKey);
    if (hs && hs.initialized && disc && disc.superview == button &&
        hs.lastDark == dark && CGRectEqualToRect(hs.lastBounds, b)) {
        return;
    }

    if (button.clipsToBounds) button.clipsToBounds = NO;
    CGFloat side = MAX(34.0, MAX(b.size.width, b.size.height) + 4.0);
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
        C18ExpStyleTopHeaderButton(plusBtn);
    }
    if ([powerBtn isKindOfClass:UIView.class]) {
        C18ExpStyleTopHeaderButton(powerBtn);
    }
}

#pragma mark - Side Page Control (Neutral Gray Active Pill, 27.3 Fluid Scroll Behavior)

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
    if (![indicators isKindOfClass:NSArray.class]) {
        indicators = C18ExpFastIvar(pageControl, gIvPageCtrlIndicators);
    }
    if (![indicators isKindOfClass:NSArray.class] || !indicators.count) return;

    UIView *activeInd = nil;
    for (UIView *ind in indicators) {
        if (![ind isKindOfClass:UIView.class]) continue;
        C18ExpStylePageIndicator(ind);
        if (!activeInd && C18FiveBool(ind, gSelIsActive)) {
            activeInd = ind;
        }
    }

    UIView *pill = objc_getAssociatedObject(pageControl, &kCC27GrayPillKey);
    if (!activeInd || CGRectIsEmpty(activeInd.frame)) {
        if (pill && !pill.hidden) pill.hidden = YES;
        return;
    }

    BOOL scrubbing = C18FiveBool(pageControl, gSelIsScrubbing);
    BOOL dark = C18ExpIsDark(pageControl);
    CGRect target = [pageControl convertRect:activeInd.bounds fromView:activeInd];
    CGFloat padX = scrubbing ? 7.0 : 5.0;
    CGFloat padY = scrubbing ? 7.0 : 5.0;
    CGRect pillFrame = CGRectInset(target, -padX, -padY);
    if (pillFrame.size.width < 22.0) {
        CGFloat d = (22.0 - pillFrame.size.width) * 0.5;
        pillFrame = CGRectInset(pillFrame, -d, 0.0);
    }
    if (pillFrame.size.height < 22.0) {
        CGFloat d = (22.0 - pillFrame.size.height) * 0.5;
        pillFrame = CGRectInset(pillFrame, 0.0, -d);
    }

    C18ExpPillState *ps = objc_getAssociatedObject(pageControl, &kCC27PillStateKey);
    if (ps && ps.initialized && pill && pill.superview == pageControl && !pill.hidden &&
        ps.lastActive == activeInd && ps.lastScrubbing == scrubbing && ps.lastDark == dark &&
        CGRectEqualToRect(ps.lastFrame, pillFrame)) {
        return;
    }

    BOOL firstCreate = (!pill || pill.superview != pageControl);
    CGFloat targetRadius = MIN(pillFrame.size.width, pillFrame.size.height) * 0.5;
    UIColor *fillCol = [UIColor colorWithWhite:0.18 alpha:(scrubbing ? 0.50 : (dark ? 0.42 : 0.34))];

    if (firstCreate) {
        pill = [[UIView alloc] initWithFrame:pillFrame];
        pill.userInteractionEnabled = NO;
        pill.clipsToBounds = YES;
        pill.layer.cornerCurve = kCACornerCurveContinuous;
        pill.layer.borderWidth = 0.0;
        pill.layer.borderColor = NULL;
        objc_setAssociatedObject(pageControl, &kCC27GrayPillKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [pageControl insertSubview:pill atIndex:0];
    }
    if (pill.hidden) pill.hidden = NO;
    if (pageControl.subviews.firstObject != pill) {
        [pageControl sendSubviewToBack:pill];
    }

    if (animated && !firstCreate && pageControl.window) {
        C18ExpEnsureBehaviors();
        C18ExpRunFluidAnimation(gBehaviorScroll, scrubbing, ^{
            pill.frame = pillFrame;
            pill.layer.cornerRadius = targetRadius;
            pill.backgroundColor = fillCol;
        });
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

#pragma mark - Edit Mode Border & Translucent Liquid Glass Resize Handle (Native Position Untouched)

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
    // Never mutate handle.center — keep ControlCenter18's native position verbatim.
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

#pragma mark - Hook Trampolines

static void H_ShellLayout(id self, SEL cmd) {
    if (oShellLayout27) ((void(*)(id, SEL))oShellLayout27)(self, cmd);
    C18ExpSyncTopHeaderButtons(self);
}

static void H_ShellDismiss(id self, SEL cmd) {
    C18ExpResetStretchForShell(self, NO, 0.0);
    if (oShellDismiss27) ((void(*)(id, SEL))oShellDismiss27)(self, cmd);
}

static void H_ShellSetEdit(id self, SEL cmd, BOOL editing) {
    if (editing) C18ExpResetStretchForShell(self, NO, 0.0);
    if (oShellSetEdit27) ((void(*)(id, SEL, BOOL))oShellSetEdit27)(self, cmd, editing);
    C18ExpSyncTopHeaderButtons(self);
}

static void H_ShellAddAnimBatch(id self, SEL cmd, id batch, id state) {
    if (oShellAddAnimBatch27) ((void(*)(id, SEL, id, id))oShellAddAnimBatch27)(self, cmd, batch, state);
    C18ExpUpdateInvokeOverscroll27(self, state);
}

static void H_ScrollDidScroll(id self, SEL cmd, UIScrollView *sv) {
    if (oScrollDidScroll27) ((void(*)(id, SEL, id))oScrollDidScroll27)(self, cmd, sv);
    C18ExpUpdateScrollElastic27(self, sv);
}

static void H_ScrollEndDrag(id self, SEL cmd, UIScrollView *sv, BOOL decelerate) {
    if (oScrollEndDrag27) ((void(*)(id, SEL, id, BOOL))oScrollEndDrag27)(self, cmd, sv, decelerate);
    if (!decelerate) {
        C18Exp27StretchState *st = C18ExpStretchStateForShell(self, NO);
        C18ExpResetStretchForShell(self, YES, st ? st.overscrollStretch : 0.0);
    }
}

static void H_ScrollEndDecel(id self, SEL cmd, UIScrollView *sv) {
    if (oScrollEndDecel27) ((void(*)(id, SEL, id))oScrollEndDecel27)(self, cmd, sv);
    C18Exp27StretchState *st = C18ExpStretchStateForShell(self, NO);
    C18ExpResetStretchForShell(self, YES, st ? st.overscrollStretch : 0.0);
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

static void H_PromLayout(id self, SEL cmd) {
    if (oPromLayout27) ((void(*)(id, SEL))oPromLayout27)(self, cmd);
    C18ExpStyleTopHeaderButton((UIView *)self);
}

static void H_PromUpdateStyle(id self, SEL cmd) {
    if (oPromUpdateStyle27) ((void(*)(id, SEL))oPromUpdateStyle27)(self, cmd);
    C18ExpStyleTopHeaderButton((UIView *)self);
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
    C18ExpStyleResizeHandle((UIView *)self);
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

    CC27_HOOK(gH_ShellLayout, gClsShell, @selector(layout), "v", @[], H_ShellLayout, oShellLayout27);
    CC27_HOOK(gH_ShellDismiss, gClsShell, sel_registerName("overlayDidDismiss"), "v", @[], H_ShellDismiss, oShellDismiss27);
    CC27_HOOK(gH_ShellSetEdit, gClsShell, sel_registerName("setEditing:"), "v", @[@"B"], H_ShellSetEdit, oShellSetEdit27);
    CC27_HOOK(gH_ShellAddAnimBatch, gClsShell, sel_registerName("addAnimationsToBatch:forState:"), "v", (@[@"@", @"@"]), H_ShellAddAnimBatch, oShellAddAnimBatch27);
    CC27_HOOK(gH_ScrollDidScroll, gClsShell, @selector(scrollViewDidScroll:), "v", @[@"@"], H_ScrollDidScroll, oScrollDidScroll27);
    CC27_HOOK(gH_ScrollEndDrag, gClsShell, @selector(scrollViewDidEndDragging:willDecelerate:), "v", (@[@"@", @"B"]), H_ScrollEndDrag, oScrollEndDrag27);
    CC27_HOOK(gH_ScrollEndDecel, gClsShell, @selector(scrollViewDidEndDecelerating:), "v", @[@"@"], H_ScrollEndDecel, oScrollEndDecel27);

    CC27_HOOK(gH_PageCtrlLayout, gClsPageCtrl, @selector(layoutSubviews), "v", @[], H_PageCtrlLayout, oPageCtrlLayout27);
    CC27_HOOK(gH_PageCtrlSetCur, gClsPageCtrl, sel_registerName("setCurrentPage:"), "v", @[@"q"], H_PageCtrlSetCur, oPageCtrlSetCur27);
    CC27_HOOK(gH_PageCtrlSetDisp, gClsPageCtrl, sel_registerName("setDisplayPage:"), "v", @[@"q"], H_PageCtrlSetDisp, oPageCtrlSetDisp27);
    CC27_HOOK(gH_PageCtrlSetScrub, gClsPageCtrl, sel_registerName("setScrubbing:"), "v", @[@"B"], H_PageCtrlSetScrub, oPageCtrlSetScrub27);
    CC27_HOOK(gH_PageCtrlSetState, gClsPageCtrl, sel_registerName("setState:"), "v", @[@"q"], H_PageCtrlSetState, oPageCtrlSetState27);

    CC27_HOOK(gH_PageIndSetActive, gClsPageInd, sel_registerName("setActive:"), "v", @[@"B"], H_PageIndSetActive, oPageIndSetActive27);
    CC27_HOOK(gH_PageIndVibrant, gClsPageInd, sel_registerName("_updateVibrantFilter"), "v", @[], H_PageIndVibrant, oPageIndVibrant27);
    CC27_HOOK(gH_PageIndLayout, gClsPageInd, @selector(layoutSubviews), "v", @[], H_PageIndLayout, oPageIndLayout27);

    if (gClsCCUIButton) {
        C18Symbols27InstallButtonGlyphGuard();
    }

    CC27_HOOK(gH_PromLayout, gClsProm, @selector(layoutSubviews), "v", @[], H_PromLayout, oPromLayout27);
    CC27_HOOK(gH_PromUpdateStyle, gClsProm, sel_registerName("_updateStyle"), "v", @[], H_PromUpdateStyle, oPromUpdateStyle27);

    CC27_HOOK(gH_EditBorderPulse, gClsEditBorder, sel_registerName("_addPulse"), "v", @[], H_EditBorderPulse, oEditBorderPulse27);
    CC27_HOOK(gH_EditBorderUpdate, gClsEditBorder, sel_registerName("updateModuleBounds:cornerRadius:"), "v", (@[@"{CGRect={CGPoint=dd}{CGSize=dd}}", @"d"]), H_EditBorderUpdate, oEditBorderUpdate27);

    CC27_HOOK(gH_ResizeInit, gClsResize, sel_registerName("initWithIconCornerRadius:"), "@", @[@"d"], H_ResizeInit, oResizeInit27);
    CC27_HOOK(gH_ResizeRadius, gClsResize, sel_registerName("setIconCornerRadius:"), "v", @[@"d"], H_ResizeRadius, oResizeRadius27);
    CC27_HOOK(gH_ResizeHighlight, gClsResize, @selector(setHighlighted:), "v", @[@"B"], H_ResizeHighlight, oResizeHighlight27);

    if (gClsShell && gClsPageCtrl && gClsCCUIButton && gClsResize) {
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
