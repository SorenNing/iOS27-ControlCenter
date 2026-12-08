#import "C18IOS27Experience.h"
#import "C18HookRuntime.h"
#import "C18Five.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>

extern void MSHookMessageEx(Class, SEL, IMP, IMP *);

// iOS 27.3 (24C5058a) Firmware-Aligned Elastic Physics & Editing Constants
// Calibrated for tactile, visibly responsive underdamped spring feel on 60/120Hz displays.
static const CGFloat kCC27ScrollDamping = 0.52;
static const CGFloat kCC27ScrollResponse = 0.52;
static const CGFloat kCC27SettlingDamping = 0.54;
static const CGFloat kCC27SettlingResponse = 0.50;
static const CGFloat kCC27StretchDamping = 0.56;
static const CGFloat kCC27StretchResponse = 0.46;
static const CGFloat kCC27VelocityForMaxStretch = 950.0;
static const CGFloat kCC27MaxModuleStretchScale = 0.11;
static const CGFloat kCC27MaxModuleSpreadDistance = 14.0;
static const CGFloat kCC27OversizeRubberband = 24.0;
static const CGFloat kCC27EditPulseWidth = 3.0;
static const CGFloat kCC27EditPulseDuration = 0.70;
static const CGFloat kCC27EditPulseMinAlpha = 0.08;

static char kCC27GlassPillKey;
static char kCC27ResizeRimKey;
static char kCC27ElasticTrackKey;
static char kCC27ScrollStateKey;
static char kCC27SliderOvershootKey;
static char kCC27PressActiveKey;

static BOOL gExpHooksFullyInstalled = NO;
static BOOL gExpRetryScheduled = NO;
static int gExpRetryCount = 0;

// Hook installation guards (strict one-time protection)
static BOOL gH_ShellPresent, gH_ShellDismiss, gH_ShellLayout, gH_ShellSetEdit;
static BOOL gH_ScrollDidScroll, gH_ScrollEndDecel, gH_ScrollEndDrag, gH_PageCtrlDidChange;
static BOOL gH_PageCtrlLayout, gH_PageCtrlSetCur, gH_PageCtrlSetDisp, gH_PageCtrlSetScrub, gH_PageCtrlSetState;
static BOOL gH_PageIndSetActive, gH_PageIndVibrant, gH_PageIndLayout;
static BOOL gH_ModTouchesBegan, gH_ModTouchesEnded, gH_ModTouchesCancelled;
static BOOL gH_CCUIButtonHighlight;
static BOOL gH_TileHighlight, gH_RoundHighlight, gH_FocusBtnHighlight;
static BOOL gH_AccHighlight, gH_PromSetSel, gH_GalleryTileHighlight, gH_MediaRouteHighlight;
static BOOL gH_EditBorderPulse, gH_EditBorderUpdate;
static BOOL gH_ResizeInit, gH_ResizeRadius, gH_ResizeHighlight;
static BOOL gH_SliderContinue, gH_SliderEnd, gH_SliderCancel, gH_SliderSetVal;

// Original IMP slots
static IMP oShellPresent27, oShellDismiss27, oShellLayout27, oShellSetEdit27;
static IMP oScrollDidScroll27, oScrollEndDecel27, oScrollEndDrag27, oPageCtrlDidChange27;
static IMP oPageCtrlLayout27, oPageCtrlSetCur27, oPageCtrlSetDisp27, oPageCtrlSetScrub27, oPageCtrlSetState27;
static IMP oPageIndSetActive27, oPageIndVibrant27, oPageIndLayout27;
static IMP oModTouchesBegan27, oModTouchesEnded27, oModTouchesCancelled27;
static IMP oCCUIButtonHighlight27;
static IMP oTileHighlight27, oRoundHighlight27, oFocusBtnHighlight27;
static IMP oAccHighlight27, oPromSetSel27, oGalleryTileHighlight27, oMediaRouteHighlight27;
static IMP oEditBorderPulse27, oEditBorderUpdate27;
static IMP oResizeInit27, oResizeRadius27, oResizeHighlight27;
static IMP oSliderContinue27, oSliderEnd27, oSliderCancel27, oSliderSetVal27;

@interface C18ExpScrollState : NSObject
@property (nonatomic) CGFloat lastOffsetY;
@property (nonatomic) CFTimeInterval lastTimestamp;
@property (nonatomic) CGFloat smoothedVelocity;
@property (nonatomic) CGFloat lastDirection;
@property (nonatomic) BOOL stretched;
@end

@implementation C18ExpScrollState
@end

// Forward declarations for ALL static helpers (strict C99 rule)
static id C18ExpIvar(id obj, const char *name);
static BOOL C18ExpIsDark(UIView *view);
static BOOL C18ExpShellIsEditing(id shell);
static BOOL C18ExpShellIsExpanded(id shell);
static CGFloat C18ExpClamp(CGFloat v, CGFloat lo, CGFloat hi);
static CGFloat C18ExpRubberband(CGFloat excess, CGFloat range);
static UIView *C18ExpBounceTargetForView(UIView *view);
static NSArray<UIView *> *C18ExpShellModules(id shell);
static void C18ExpAnimateSpringPress(UIView *view, BOOL highlighted, CGFloat pressedScale);
static void C18ExpConfigureScrollView(UIScrollView *sv);
static void C18ExpApplyScrollStretch(id shell, UIScrollView *sv, CGFloat velocityY, CGFloat overscrollY);
static void C18ExpSettleScrollStretch(id shell, BOOL animated, CGFloat kickDir, CGFloat damping, CGFloat response);
static void C18ExpTriggerPresentBounce(id shell);
static void C18ExpUpdatePageControlGlass(UIView *pageControl, BOOL animated);
static void C18ExpStylePageIndicator(UIView *indicator);
static void C18ExpStyleEditBorder(UIView *borderView);
static void C18ExpStyleResizeHandle(UIView *handle);
static void C18ExpApplySliderOverdrag(UIView *slider, UITouch *touch);
static void C18ExpResetSliderElastic(UIView *slider, BOOL animated);
static void C18ExpInstallAllHooks(void);

// Hook function forward declarations (strict C99 rule)
static void H_ShellPresent(id self, SEL cmd);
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
static void H_ModTouchesBegan(id self, SEL cmd, NSSet *touches, UIEvent *event);
static void H_ModTouchesEnded(id self, SEL cmd, NSSet *touches, UIEvent *event);
static void H_ModTouchesCancelled(id self, SEL cmd, NSSet *touches, UIEvent *event);
static void H_CCUIButtonHighlight(id self, SEL cmd, BOOL highlighted);
static void H_TileHighlight(id self, SEL cmd, BOOL highlighted);
static void H_RoundHighlight(id self, SEL cmd, BOOL highlighted);
static void H_FocusBtnHighlight(id self, SEL cmd, BOOL highlighted);
static void H_AccHighlight(id self, SEL cmd, BOOL highlighted);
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

#pragma mark - Helpers

static id C18ExpIvar(id obj, const char *name) {
    if (!obj || !name) return nil;
    Ivar iv = class_getInstanceVariable(object_getClass(obj), name);
    if (!iv) return nil;
    const char *enc = ivar_getTypeEncoding(iv);
    if (!enc || enc[0] != '@' || enc[1] == '?') return nil;
    return object_getIvar(obj, iv);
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
    return C18FiveBool(shell, sel_registerName("isEditing"));
}

static BOOL C18ExpShellIsExpanded(id shell) {
    if (!shell) return NO;
    return C18FiveBool(shell, sel_registerName("isExpanded"));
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

static UIView *C18ExpBounceTargetForView(UIView *view) {
    if (![view isKindOfClass:UIView.class]) return nil;
    Class cConn = objc_getClass("C18ConnectivityView");
    Class cMod = objc_getClass("C18ModuleView");
    UIView *cur = view;
    for (int depth = 0; cur && depth < 12; depth++) {
        if (cConn && [cur isKindOfClass:cConn]) {
            // Inside 2x2 connectivity group: bounce only the individual button, not the whole 2x2 container.
            return view;
        }
        if (cMod && [cur isKindOfClass:cMod]) {
            UIView *tc = C18ExpIvar(cur, "_transformContainer");
            return [tc isKindOfClass:UIView.class] ? tc : cur;
        }
        cur = cur.superview;
    }
    return view;
}

static NSArray<UIView *> *C18ExpShellModules(id shell) {
    if (!shell) return nil;
    id mods = C18FiveObject(shell, sel_registerName("moduleViews"));
    if ([mods isKindOfClass:NSArray.class] && [(NSArray *)mods count] > 0) {
        return (NSArray<UIView *> *)mods;
    }
    id iv = C18ExpIvar(shell, "_modules");
    if ([iv isKindOfClass:NSArray.class]) return (NSArray<UIView *> *)iv;
    return nil;
}

static void C18ExpAnimateSpringPress(UIView *view, BOOL highlighted, CGFloat pressedScale) {
    if (!NSThread.isMainThread || ![view isKindOfClass:UIView.class] || !view.window) return;
    id shell = C18FiveLiveShell();
    if (C18ExpShellIsEditing(shell)) return;

    NSNumber *prevState = objc_getAssociatedObject(view, &kCC27PressActiveKey);
    BOOL wasHighlighted = prevState ? prevState.boolValue : NO;
    if (wasHighlighted == highlighted) return;
    objc_setAssociatedObject(view, &kCC27PressActiveKey, @(highlighted), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    CGAffineTransform target = highlighted
        ? CGAffineTransformMakeScale(pressedScale, pressedScale)
        : CGAffineTransformIdentity;
    // Tactile press squish + crisp underdamped jelly pop on release
    CGFloat damping = highlighted ? 0.65 : 0.46;
    CGFloat duration = highlighted ? 0.22 : 0.46;
    CGFloat velocity = highlighted ? 0.0 : 0.90;
    [UIView animateWithDuration:duration
                          delay:0.0
         usingSpringWithDamping:damping
          initialSpringVelocity:velocity
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         view.transform = target;
                     }
                     completion:nil];
}

#pragma mark - Elastic Paging, Overscroll Rubberband & Presentation Bounce

static void C18ExpConfigureScrollView(UIScrollView *sv) {
    if (![sv isKindOfClass:UIScrollView.class]) return;
    if (!sv.bounces) sv.bounces = YES;
    if (!sv.alwaysBounceVertical) sv.alwaysBounceVertical = YES;
}

static void C18ExpApplyScrollStretch(id shell, UIScrollView *sv, CGFloat velocityY, CGFloat overscrollY) {
    if (!NSThread.isMainThread || !shell || !sv) return;
    if (C18ExpShellIsEditing(shell) || C18ExpShellIsExpanded(shell)) {
        C18ExpSettleScrollStretch(shell, NO, 0.0, kCC27StretchDamping, kCC27StretchResponse);
        return;
    }
    NSArray<UIView *> *mods = C18ExpShellModules(shell);
    if (!mods.count) return;

    CGFloat velNorm = C18ExpClamp(velocityY / kCC27VelocityForMaxStretch, -1.0, 1.0);
    CGFloat rubNorm = C18ExpRubberband(overscrollY, kCC27OversizeRubberband);
    CGFloat norm = C18ExpClamp(velNorm * 0.78 + rubNorm * 0.95, -1.0, 1.0);

    C18ExpScrollState *st = objc_getAssociatedObject(shell, &kCC27ScrollStateKey);
    if (!st) {
        st = [C18ExpScrollState new];
        objc_setAssociatedObject(shell, &kCC27ScrollStateKey, st, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (fabs(norm) > 0.04) {
        st.lastDirection = (norm >= 0.0) ? 1.0 : -1.0;
    }

    if (fabs(norm) < 0.015) {
        if (st.stretched) {
            C18ExpSettleScrollStretch(shell, YES, st.lastDirection, kCC27StretchDamping, kCC27StretchResponse);
        }
        return;
    }
    st.stretched = YES;

    CGFloat absN = fabs(norm);
    CGFloat scaleY = 1.0 + absN * kCC27MaxModuleStretchScale;
    CGFloat scaleX = 1.0 - absN * (kCC27MaxModuleStretchScale * 0.36);
    CGRect visRect = CGRectInset(sv.bounds, 0.0, -sv.bounds.size.height * 0.35);
    CGFloat midY = CGRectGetMidY(sv.bounds);
    CGFloat halfH = MAX(sv.bounds.size.height * 0.5, 1.0);

    for (UIView *mod in mods) {
        if (![mod isKindOfClass:UIView.class] || mod.hidden || !mod.superview) continue;
        CGRect rectInScroll = [sv convertRect:mod.bounds fromView:mod];
        if (!CGRectIntersectsRect(rectInScroll, visRect)) continue;
        UIView *tc = C18ExpIvar(mod, "_transformContainer");
        UIView *target = [tc isKindOfClass:UIView.class] ? tc : mod;
        CGFloat relY = C18ExpClamp((CGRectGetMidY(rectInScroll) - midY) / halfH, -1.25, 1.25);
        CGFloat spreadY = relY * norm * kCC27MaxModuleSpreadDistance;
        CGFloat rubShiftY = -rubNorm * 16.0;
        CGAffineTransform t = CGAffineTransformMakeTranslation(0.0, spreadY + rubShiftY);
        t = CGAffineTransformScale(t, scaleX, scaleY);
        target.transform = t;
        objc_setAssociatedObject(target, &kCC27ElasticTrackKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void C18ExpSettleScrollStretch(id shell, BOOL animated, CGFloat kickDir, CGFloat damping, CGFloat response) {
    if (!NSThread.isMainThread || !shell) return;
    C18ExpScrollState *st = objc_getAssociatedObject(shell, &kCC27ScrollStateKey);
    BOOL wasStretched = st ? st.stretched : NO;
    if (st) {
        st.stretched = NO;
        st.smoothedVelocity = 0.0;
    }
    NSArray<UIView *> *mods = C18ExpShellModules(shell);
    if (!mods.count) return;

    UIScrollView *sv = C18ExpIvar(shell, "_scroll");
    CGRect visRect = [sv isKindOfClass:UIScrollView.class]
        ? CGRectInset(sv.bounds, 0.0, -sv.bounds.size.height * 0.20)
        : CGRectZero;

    NSMutableArray<UIView *> *targets = [NSMutableArray array];
    for (UIView *mod in mods) {
        if (![mod isKindOfClass:UIView.class]) continue;
        UIView *tc = C18ExpIvar(mod, "_transformContainer");
        UIView *target = [tc isKindOfClass:UIView.class] ? tc : mod;
        BOOL tracked = (objc_getAssociatedObject(target, &kCC27ElasticTrackKey) != nil);
        BOOL visible = NO;
        if (animated && fabs(kickDir) > 0.1 && !mod.hidden && mod.superview && [sv isKindOfClass:UIScrollView.class]) {
            CGRect r = [sv convertRect:mod.bounds fromView:mod];
            visible = CGRectIntersectsRect(r, visRect);
        }
        if (tracked || visible) {
            [targets addObject:target];
        }
    }
    if (!targets.count) return;

    if (!animated || C18ExpShellIsEditing(shell) || C18ExpShellIsExpanded(shell)) {
        for (UIView *v in targets) {
            v.transform = CGAffineTransformIdentity;
            objc_setAssociatedObject(v, &kCC27ElasticTrackKey, nil, OBJC_ASSOCIATION_ASSIGN);
        }
        return;
    }

    // If UIScrollView settled without prior stretch (e.g. quick flick or page rail jump),
    // seed a crisp directional landing displacement so the underdamped spring visibly overshoots & settles.
    if (!wasStretched && fabs(kickDir) > 0.1) {
        CGAffineTransform kick = CGAffineTransformMakeTranslation(0.0, -kickDir * 8.0);
        kick = CGAffineTransformScale(kick, 0.975, 1.045);
        for (UIView *v in targets) {
            v.transform = kick;
        }
    }

    NSUInteger idx = 0;
    for (UIView *v in targets) {
        CGFloat delay = MIN((CGFloat)idx * 0.006, 0.048);
        idx++;
        objc_setAssociatedObject(v, &kCC27ElasticTrackKey, nil, OBJC_ASSOCIATION_ASSIGN);
        [UIView animateWithDuration:response
                              delay:delay
             usingSpringWithDamping:damping
              initialSpringVelocity:0.70
                            options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
                             v.transform = CGAffineTransformIdentity;
                         }
                         completion:nil];
    }
}

static void C18ExpTriggerPresentBounce(id shell) {
    if (!NSThread.isMainThread || !shell) return;
    if (C18ExpShellIsEditing(shell) || C18ExpShellIsExpanded(shell)) return;
    UIScrollView *sv = C18ExpIvar(shell, "_scroll");
    NSArray<UIView *> *mods = C18ExpShellModules(shell);
    if (![sv isKindOfClass:UIScrollView.class] || !mods.count) return;

    CGRect visRect = sv.bounds;
    if (visRect.size.height < 40.0) return;

    NSMutableArray<UIView *> *visTargets = [NSMutableArray array];
    for (UIView *mod in mods) {
        if (![mod isKindOfClass:UIView.class] || mod.hidden || !mod.superview) continue;
        CGRect r = [sv convertRect:mod.bounds fromView:mod];
        if (!CGRectIntersectsRect(r, visRect)) continue;
        UIView *tc = C18ExpIvar(mod, "_transformContainer");
        UIView *target = [tc isKindOfClass:UIView.class] ? tc : mod;
        [visTargets addObject:target];
    }
    if (!visTargets.count) return;

    CGAffineTransform seed = CGAffineTransformMakeTranslation(0.0, 9.0);
    seed = CGAffineTransformScale(seed, 0.97, 1.035);
    NSUInteger idx = 0;
    for (UIView *v in visTargets) {
        v.transform = seed;
        CGFloat delay = MIN((CGFloat)idx * 0.008, 0.064);
        idx++;
        [UIView animateWithDuration:0.46
                              delay:delay
             usingSpringWithDamping:0.54
              initialSpringVelocity:0.65
                            options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
                             v.transform = CGAffineTransformIdentity;
                         }
                         completion:nil];
    }
}

#pragma mark - Side Page Control (27.3 Translucent Icons + Glass Active Pill)

static void C18ExpStylePageIndicator(UIView *indicator) {
    if (!NSThread.isMainThread || ![indicator isKindOfClass:UIView.class]) return;
    BOOL active = C18FiveBool(indicator, sel_registerName("isActive"));
    UIImageView *iv = C18FiveObject(indicator, sel_registerName("imageView"));
    if (![iv isKindOfClass:UIImageView.class]) {
        iv = C18ExpIvar(indicator, "_imageView");
    }
    if ([iv isKindOfClass:UIImageView.class]) {
        // Clear dark/blackened vibrantColorMatrix filter from CC18 so unselected icons stay legible white.
        if (iv.layer.filters.count > 0) iv.layer.filters = nil;
        if (iv.layer.compositingFilter) iv.layer.compositingFilter = nil;
        iv.tintColor = UIColor.whiteColor;
        iv.alpha = active ? 1.0 : 0.52;
    }
    if (indicator.layer.filters.count > 0) indicator.layer.filters = nil;
    indicator.alpha = 1.0;
}

static void C18ExpUpdatePageControlGlass(UIView *pageControl, BOOL animated) {
    if (!NSThread.isMainThread || ![pageControl isKindOfClass:UIView.class]) return;
    NSArray *indicators = C18FiveObject(pageControl, sel_registerName("indicatorViews"));
    if (![indicators isKindOfClass:NSArray.class] || !indicators.count) {
        indicators = C18ExpIvar(pageControl, "_indicators");
    }
    if (![indicators isKindOfClass:NSArray.class] || !indicators.count) return;

    UIView *activeInd = nil;
    CGRect unionRect = CGRectNull;
    for (UIView *ind in indicators) {
        if (![ind isKindOfClass:UIView.class]) continue;
        C18ExpStylePageIndicator(ind);
        CGRect r = [pageControl convertRect:ind.bounds fromView:ind];
        if (isfinite(r.origin.x) && isfinite(r.origin.y) && r.size.width > 0.5 && r.size.height > 0.5) {
            unionRect = CGRectIsNull(unionRect) ? r : CGRectUnion(unionRect, r);
        }
        if (C18FiveBool(ind, sel_registerName("isActive"))) {
            activeInd = ind;
        }
    }
    if (!activeInd) activeInd = indicators.firstObject;
    if (!activeInd) return;

    BOOL scrubbing = C18FiveBool(pageControl, sel_registerName("isScrubbingInteraction"));
    UIView *container = activeInd.superview ?: pageControl;
    CGRect targetRect = [container convertRect:activeInd.bounds fromView:activeInd];
    if (!isfinite(targetRect.origin.x) || targetRect.size.width < 2.0 || targetRect.size.height < 2.0) return;

    CGFloat pillW = MAX(targetRect.size.width + 10.0, 24.0);
    CGFloat pillH = MAX(targetRect.size.height + 10.0, 24.0);
    CGRect pillFrame = CGRectMake(CGRectGetMidX(targetRect) - pillW * 0.5,
                                  CGRectGetMidY(targetRect) - pillH * 0.5,
                                  pillW, pillH);
    if (scrubbing && !CGRectIsNull(unionRect)) {
        CGRect rail = [container convertRect:unionRect fromView:pageControl];
        CGFloat rw = MAX(rail.size.width + 14.0, 28.0);
        pillFrame = CGRectMake(CGRectGetMidX(rail) - rw * 0.5,
                               CGRectGetMinY(rail) - 8.0,
                               rw,
                               rail.size.height + 16.0);
    }

    UIVisualEffectView *pill = objc_getAssociatedObject(pageControl, &kCC27GlassPillKey);
    BOOL dark = C18ExpIsDark(pageControl);
    if (!pill || pill.superview != container) {
        UIBlurEffectStyle st = dark ? UIBlurEffectStyleSystemUltraThinMaterialDark : UIBlurEffectStyleSystemUltraThinMaterialLight;
        pill = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:st]];
        pill.userInteractionEnabled = NO;
        pill.clipsToBounds = YES;
        pill.layer.cornerCurve = kCACornerCurveContinuous;
        pill.layer.borderWidth = 0.5;
        objc_setAssociatedObject(pageControl, &kCC27GlassPillKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [container insertSubview:pill atIndex:0];
        pill.frame = pillFrame;
        pill.layer.cornerRadius = MIN(pillFrame.size.width, pillFrame.size.height) * 0.5;
    }
    if (container.subviews.firstObject != pill) {
        [container sendSubviewToBack:pill];
    }

    UIColor *fillCol = scrubbing
        ? [UIColor colorWithWhite:1.0 alpha:(dark ? 0.22 : 0.30)]
        : [UIColor colorWithWhite:1.0 alpha:(dark ? 0.16 : 0.24)];
    CGColorRef borderCol = [UIColor colorWithWhite:1.0 alpha:(scrubbing ? 0.36 : 0.22)].CGColor;
    CGFloat targetRadius = MIN(pillFrame.size.width, pillFrame.size.height) * 0.5;

    void (^applyFrame)(void) = ^{
        pill.frame = pillFrame;
        pill.layer.cornerRadius = targetRadius;
        pill.contentView.backgroundColor = fillCol;
        pill.layer.borderColor = borderCol;
    };

    if (animated && pill.window) {
        [UIView animateWithDuration:0.42
                              delay:0.0
             usingSpringWithDamping:0.58
              initialSpringVelocity:0.45
                            options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                         animations:applyFrame
                         completion:nil];
    } else {
        applyFrame();
    }
}

#pragma mark - Edit Border Pulse & Translucent Liquid Glass Resize Handle

static void C18ExpStyleEditBorder(UIView *borderView) {
    if (!NSThread.isMainThread || ![borderView isKindOfClass:UIView.class]) return;
    UIView *inner = C18ExpIvar(borderView, "_border");
    CALayer *targetLayer = nil;
    if ([inner isKindOfClass:UIView.class] && inner.layer.sublayers.count > 0) {
        for (CALayer *sub in inner.layer.sublayers) {
            if ([sub isKindOfClass:CAShapeLayer.class]) {
                CAShapeLayer *sl = (CAShapeLayer *)sub;
                sl.lineWidth = kCC27EditPulseWidth;
                sl.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.85].CGColor;
                targetLayer = sl;
                break;
            }
        }
    }
    if (!targetLayer && [inner isKindOfClass:UIView.class] && inner.layer.borderWidth > 0.0) {
        inner.layer.borderWidth = kCC27EditPulseWidth;
        inner.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.85].CGColor;
        targetLayer = inner.layer;
    }
    if (targetLayer) {
        CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
        pulse.fromValue = @(0.92);
        pulse.toValue = @(kCC27EditPulseMinAlpha);
        pulse.duration = kCC27EditPulseDuration;
        pulse.autoreverses = YES;
        pulse.repeatCount = HUGE_VALF;
        pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [targetLayer addAnimation:pulse forKey:@"cc27.editPulse"];
    }
}

static void C18ExpStyleResizeHandle(UIView *handle) {
    if (!NSThread.isMainThread || ![handle isKindOfClass:UIView.class]) return;
    // Never mutate handle.center or handle.frame (managed strictly by C18GlassEditHandle.inc).
    BOOL dark = C18ExpIsDark(handle);
    BOOL hi = C18FiveBool(handle, sel_registerName("highlighted")) || C18FiveBool(handle, @selector(isHighlighted));

    // Reduce heavy opaque gray _material so the handle reads as crisp translucent glass.
    UIView *material = C18ExpIvar(handle, "_material");
    if ([material isKindOfClass:UIView.class]) {
        material.alpha = hi ? 0.52 : 0.24;
    }
    UIView *whiteTint = C18ExpIvar(handle, "_whiteTint");
    if ([whiteTint isKindOfClass:UIView.class]) {
        whiteTint.alpha = hi ? 0.50 : (dark ? 0.20 : 0.28);
    }

    // Place specular glass rim on handle.layer (outside _content's mask) so outer edge is not clipped.
    UIView *content = C18ExpIvar(handle, "_content");
    id shapeObj = C18ExpIvar(handle, "_shape");
    if ([content isKindOfClass:UIView.class] && [shapeObj isKindOfClass:CAShapeLayer.class]) {
        CAShapeLayer *shape = (CAShapeLayer *)shapeObj;
        CAShapeLayer *rim = objc_getAssociatedObject(handle, &kCC27ResizeRimKey);
        if (!rim || rim.superlayer != handle.layer) {
            [rim removeFromSuperlayer];
            rim = [CAShapeLayer layer];
            rim.fillColor = NULL;
            rim.lineCap = kCALineCapRound;
            rim.lineJoin = kCALineJoinRound;
            objc_setAssociatedObject(handle, &kCC27ResizeRimKey, rim, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [handle.layer addSublayer:rim];
        }
        rim.frame = content.frame;
        rim.path = shape.path;
        rim.lineWidth = hi ? 1.5 : 1.0;
        rim.strokeColor = [UIColor colorWithWhite:1.0 alpha:(hi ? 0.88 : (dark ? 0.56 : 0.66))].CGColor;
    }
    handle.layer.shadowColor = UIColor.blackColor.CGColor;
    handle.layer.shadowOpacity = 0.20f;
    handle.layer.shadowRadius = 2.8;
    handle.layer.shadowOffset = CGSizeMake(0.0, 1.5);
}

#pragma mark - Slider Over-Drag Rubberband Elasticity

static void C18ExpApplySliderOverdrag(UIView *slider, UITouch *touch) {
    if (!NSThread.isMainThread || ![slider isKindOfClass:UIView.class] || !slider.window || !touch) return;
    id shell = C18FiveLiveShell();
    if (C18ExpShellIsEditing(shell)) return;

    CGRect b = slider.bounds;
    if (b.size.width < 12.0 || b.size.height < 12.0) return;

    BOOL horizontal = (b.size.width > b.size.height * 1.15);
    CGPoint pt = [touch locationInView:slider];
    CGFloat excess = 0.0;
    if (horizontal) {
        if (pt.x > b.size.width) excess = pt.x - b.size.width;
        else if (pt.x < 0.0) excess = pt.x;
    } else {
        if (pt.y < 0.0) excess = -pt.y; // dragged past top (100%)
        else if (pt.y > b.size.height) excess = b.size.height - pt.y; // dragged past bottom (0%)
    }

    if (fabs(excess) < 1.0) {
        if (objc_getAssociatedObject(slider, &kCC27SliderOvershootKey)) {
            C18ExpResetSliderElastic(slider, YES);
        }
        return;
    }

    objc_setAssociatedObject(slider, &kCC27SliderOvershootKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat rub = C18ExpRubberband(excess, kCC27OversizeRubberband * 1.2);
    CGFloat absR = fabs(rub);
    CGFloat sx = horizontal ? (1.0 + absR * 0.11) : (1.0 - absR * 0.05);
    CGFloat sy = horizontal ? (1.0 - absR * 0.05) : (1.0 + absR * 0.11);
    CGFloat shift = horizontal ? (rub * 9.0) : (-rub * 9.0);
    CGAffineTransform t = CGAffineTransformMakeTranslation(horizontal ? shift : 0.0, horizontal ? 0.0 : shift);
    t = CGAffineTransformScale(t, sx, sy);
    slider.transform = t;
}

static void C18ExpResetSliderElastic(UIView *slider, BOOL animated) {
    if (!NSThread.isMainThread || ![slider isKindOfClass:UIView.class]) return;
    objc_setAssociatedObject(slider, &kCC27SliderOvershootKey, nil, OBJC_ASSOCIATION_ASSIGN);
    if (CGAffineTransformIsIdentity(slider.transform)) return;
    if (!animated) {
        slider.transform = CGAffineTransformIdentity;
        return;
    }
    [UIView animateWithDuration:0.46
                          delay:0.0
         usingSpringWithDamping:0.48
          initialSpringVelocity:0.75
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         slider.transform = CGAffineTransformIdentity;
                     }
                     completion:nil];
}

#pragma mark - Hook Implementations

static void H_ShellPresent(id self, SEL cmd) {
    if (oShellPresent27) ((void(*)(id, SEL))oShellPresent27)(self, cmd);
    UIScrollView *sv = C18ExpIvar(self, "_scroll");
    C18ExpConfigureScrollView(sv);
    UIView *pc = C18ExpIvar(self, "_pageControl");
    if ([pc isKindOfClass:UIView.class]) C18ExpUpdatePageControlGlass(pc, NO);
    C18ExpTriggerPresentBounce(self);
}

static void H_ShellDismiss(id self, SEL cmd) {
    C18ExpSettleScrollStretch(self, NO, 0.0, kCC27StretchDamping, kCC27StretchResponse);
    if (oShellDismiss27) ((void(*)(id, SEL))oShellDismiss27)(self, cmd);
}

static void H_ShellLayout(id self, SEL cmd) {
    if (oShellLayout27) ((void(*)(id, SEL))oShellLayout27)(self, cmd);
    UIScrollView *sv = C18ExpIvar(self, "_scroll");
    C18ExpConfigureScrollView(sv);
    UIView *pc = C18ExpIvar(self, "_pageControl");
    if ([pc isKindOfClass:UIView.class]) C18ExpUpdatePageControlGlass(pc, NO);
}

static void H_ShellSetEdit(id self, SEL cmd, BOOL editing) {
    if (editing) {
        C18ExpSettleScrollStretch(self, NO, 0.0, kCC27StretchDamping, kCC27StretchResponse);
    }
    if (oShellSetEdit27) ((void(*)(id, SEL, BOOL))oShellSetEdit27)(self, cmd, editing);
}

static void H_ScrollDidScroll(id self, SEL cmd, UIScrollView *sv) {
    if (oScrollDidScroll27) ((void(*)(id, SEL, id))oScrollDidScroll27)(self, cmd, sv);
    if (![sv isKindOfClass:UIScrollView.class]) return;
    UIScrollView *shellScroll = C18ExpIvar(self, "_scroll");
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
        st.smoothedVelocity = st.smoothedVelocity * 0.50 + instVel * 0.50;
    } else {
        st.smoothedVelocity = 0.0;
    }

    CGFloat minY = -sv.adjustedContentInset.top;
    CGFloat maxY = MAX(minY, sv.contentSize.height - sv.bounds.size.height + sv.adjustedContentInset.bottom);
    CGFloat overscroll = 0.0;
    if (sv.contentOffset.y < minY) overscroll = sv.contentOffset.y - minY;
    else if (sv.contentOffset.y > maxY) overscroll = sv.contentOffset.y - maxY;

    if (sv.isDragging || sv.isTracking || fabs(overscroll) > 0.5) {
        C18ExpApplyScrollStretch(self, sv, st.smoothedVelocity, overscroll);
    } else if (st.stretched && fabs(st.smoothedVelocity) < 90.0) {
        C18ExpSettleScrollStretch(self, YES, st.lastDirection, kCC27SettlingDamping, kCC27SettlingResponse);
    }
}

static void H_ScrollEndDecel(id self, SEL cmd, UIScrollView *sv) {
    if (oScrollEndDecel27) ((void(*)(id, SEL, id))oScrollEndDecel27)(self, cmd, sv);
    C18ExpScrollState *st = objc_getAssociatedObject(self, &kCC27ScrollStateKey);
    CGFloat dir = (st && fabs(st.lastDirection) > 0.1) ? st.lastDirection : 1.0;
    C18ExpSettleScrollStretch(self, YES, dir, kCC27ScrollDamping, kCC27ScrollResponse);
}

static void H_ScrollEndDrag(id self, SEL cmd, UIScrollView *sv, BOOL decelerate) {
    if (oScrollEndDrag27) ((void(*)(id, SEL, id, BOOL))oScrollEndDrag27)(self, cmd, sv, decelerate);
    if (!decelerate) {
        C18ExpScrollState *st = objc_getAssociatedObject(self, &kCC27ScrollStateKey);
        CGFloat dir = (st && fabs(st.lastDirection) > 0.1) ? st.lastDirection : 1.0;
        C18ExpSettleScrollStretch(self, YES, dir, kCC27ScrollDamping, kCC27ScrollResponse);
    }
}

static void H_PageCtrlDidChange(id self, SEL cmd, id sender) {
    if (oPageCtrlDidChange27) ((void(*)(id, SEL, id))oPageCtrlDidChange27)(self, cmd, sender);
    C18ExpSettleScrollStretch(self, YES, 1.0, kCC27ScrollDamping, kCC27ScrollResponse);
}

static void H_PageCtrlLayout(id self, SEL cmd) {
    if (oPageCtrlLayout27) ((void(*)(id, SEL))oPageCtrlLayout27)(self, cmd);
    C18ExpUpdatePageControlGlass((UIView *)self, NO);
}

static void H_PageCtrlSetCur(id self, SEL cmd, NSInteger page) {
    if (oPageCtrlSetCur27) ((void(*)(id, SEL, NSInteger))oPageCtrlSetCur27)(self, cmd, page);
    C18ExpUpdatePageControlGlass((UIView *)self, YES);
}

static void H_PageCtrlSetDisp(id self, SEL cmd, NSInteger page) {
    if (oPageCtrlSetDisp27) ((void(*)(id, SEL, NSInteger))oPageCtrlSetDisp27)(self, cmd, page);
    C18ExpUpdatePageControlGlass((UIView *)self, YES);
}

static void H_PageCtrlSetScrub(id self, SEL cmd, BOOL scrubbing) {
    if (oPageCtrlSetScrub27) ((void(*)(id, SEL, BOOL))oPageCtrlSetScrub27)(self, cmd, scrubbing);
    C18ExpUpdatePageControlGlass((UIView *)self, YES);
}

static void H_PageCtrlSetState(id self, SEL cmd, NSInteger state) {
    if (oPageCtrlSetState27) ((void(*)(id, SEL, NSInteger))oPageCtrlSetState27)(self, cmd, state);
    C18ExpUpdatePageControlGlass((UIView *)self, YES);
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

static void H_ModTouchesBegan(id self, SEL cmd, NSSet *touches, UIEvent *event) {
    if (oModTouchesBegan27) ((void(*)(id, SEL, id, id))oModTouchesBegan27)(self, cmd, touches, event);
    UIView *content = C18ExpIvar(self, "_contentView");
    Class cConn = objc_getClass("C18ConnectivityView");
    if (cConn && [content isKindOfClass:cConn]) return;
    UIView *tc = C18ExpIvar(self, "_transformContainer");
    C18ExpAnimateSpringPress([tc isKindOfClass:UIView.class] ? tc : (UIView *)self, YES, 0.90);
}

static void H_ModTouchesEnded(id self, SEL cmd, NSSet *touches, UIEvent *event) {
    if (oModTouchesEnded27) ((void(*)(id, SEL, id, id))oModTouchesEnded27)(self, cmd, touches, event);
    UIView *tc = C18ExpIvar(self, "_transformContainer");
    C18ExpAnimateSpringPress([tc isKindOfClass:UIView.class] ? tc : (UIView *)self, NO, 0.90);
}

static void H_ModTouchesCancelled(id self, SEL cmd, NSSet *touches, UIEvent *event) {
    if (oModTouchesCancelled27) ((void(*)(id, SEL, id, id))oModTouchesCancelled27)(self, cmd, touches, event);
    UIView *tc = C18ExpIvar(self, "_transformContainer");
    C18ExpAnimateSpringPress([tc isKindOfClass:UIView.class] ? tc : (UIView *)self, NO, 0.90);
}

static void H_CCUIButtonHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oCCUIButtonHighlight27) ((void(*)(id, SEL, BOOL))oCCUIButtonHighlight27)(self, cmd, highlighted);
    UIView *target = C18ExpBounceTargetForView((UIView *)self);
    C18ExpAnimateSpringPress(target, highlighted, 0.90);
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
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.90);
}

static void H_AccHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oAccHighlight27) ((void(*)(id, SEL, BOOL))oAccHighlight27)(self, cmd, highlighted);
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.90);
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
    C18ExpStyleResizeHandle((UIView *)self);
}

static void H_ResizeHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oResizeHighlight27) ((void(*)(id, SEL, BOOL))oResizeHighlight27)(self, cmd, highlighted);
    if (!NSThread.isMainThread) return;
    UIView *v = (UIView *)self;
    C18ExpStyleResizeHandle(v);
    CGAffineTransform target = highlighted ? CGAffineTransformMakeScale(1.16, 1.16) : CGAffineTransformIdentity;
    [UIView animateWithDuration:highlighted ? 0.20 : 0.36
                          delay:0.0
         usingSpringWithDamping:0.52
          initialSpringVelocity:0.65
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ v.transform = target; }
                     completion:nil];
}

static BOOL H_SliderContinue(id self, SEL cmd, UITouch *touch, UIEvent *event) {
    BOOL cont = oSliderContinue27 ? ((BOOL(*)(id, SEL, id, id))oSliderContinue27)(self, cmd, touch, event) : YES;
    C18ExpApplySliderOverdrag((UIView *)self, touch);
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
        C18ExpResetSliderElastic((UIView *)self, YES);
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

    Class cShell = objc_getClass("C18Shell");
    Class cPageCtrl = objc_getClass("C18PageControl");
    Class cPageInd = objc_getClass("C18PageIndicatorView");
    Class cModView = objc_getClass("C18ModuleView");
    Class cCCUIButton = objc_getClass("CCUIButtonModuleView");
    Class cAcc = objc_getClass("C18AccessoryButton");
    Class cProm = objc_getClass("C18ProminentButton");
    Class cTile = objc_getClass("C18Tile");
    Class cRound = objc_getClass("C18RoundButton");
    Class cFocusBtn = objc_getClass("C18FocusButton");
    Class cEditBorder = objc_getClass("C18EditBorderView");
    Class cResize = objc_getClass("C18ResizeHandle");
    Class cGalleryTile = objc_getClass("C18GalleryTileView");
    Class cMediaRoute = objc_getClass("C18MediaRouteButton");
    Class cSlider = objc_getClass("CCUIContinuousSliderView") ?: objc_getClass("CCUIBaseSliderView");

    CC27_HOOK(gH_ShellPresent, cShell, sel_registerName("overlayDidPresent"), "v", @[], H_ShellPresent, oShellPresent27);
    CC27_HOOK(gH_ShellDismiss, cShell, sel_registerName("overlayDidDismiss"), "v", @[], H_ShellDismiss, oShellDismiss27);
    CC27_HOOK(gH_ShellLayout, cShell, @selector(layout), "v", @[], H_ShellLayout, oShellLayout27);
    CC27_HOOK(gH_ShellSetEdit, cShell, sel_registerName("setEditing:"), "v", @[@"B"], H_ShellSetEdit, oShellSetEdit27);
    CC27_HOOK(gH_ScrollDidScroll, cShell, @selector(scrollViewDidScroll:), "v", @[@"@"], H_ScrollDidScroll, oScrollDidScroll27);
    CC27_HOOK(gH_ScrollEndDecel, cShell, @selector(scrollViewDidEndDecelerating:), "v", @[@"@"], H_ScrollEndDecel, oScrollEndDecel27);
    CC27_HOOK(gH_ScrollEndDrag, cShell, @selector(scrollViewDidEndDragging:willDecelerate:), "v", (@[@"@", @"B"]), H_ScrollEndDrag, oScrollEndDrag27);
    CC27_HOOK(gH_PageCtrlDidChange, cShell, sel_registerName("_pageControlDidChange:"), "v", @[@"@"], H_PageCtrlDidChange, oPageCtrlDidChange27);

    CC27_HOOK(gH_PageCtrlLayout, cPageCtrl, @selector(layoutSubviews), "v", @[], H_PageCtrlLayout, oPageCtrlLayout27);
    CC27_HOOK(gH_PageCtrlSetCur, cPageCtrl, sel_registerName("setCurrentPage:"), "v", @[@"q"], H_PageCtrlSetCur, oPageCtrlSetCur27);
    CC27_HOOK(gH_PageCtrlSetDisp, cPageCtrl, sel_registerName("_setDisplayedPage:"), "v", @[@"q"], H_PageCtrlSetDisp, oPageCtrlSetDisp27);
    CC27_HOOK(gH_PageCtrlSetScrub, cPageCtrl, sel_registerName("_setScrubbing:"), "v", @[@"B"], H_PageCtrlSetScrub, oPageCtrlSetScrub27);
    CC27_HOOK(gH_PageCtrlSetState, cPageCtrl, sel_registerName("setInteractionState:"), "v", @[@"q"], H_PageCtrlSetState, oPageCtrlSetState27);

    CC27_HOOK(gH_PageIndSetActive, cPageInd, sel_registerName("setActive:"), "v", @[@"B"], H_PageIndSetActive, oPageIndSetActive27);
    CC27_HOOK(gH_PageIndVibrant, cPageInd, sel_registerName("_updateVibrantColorMatrix"), "v", @[], H_PageIndVibrant, oPageIndVibrant27);
    CC27_HOOK(gH_PageIndLayout, cPageInd, @selector(layoutSubviews), "v", @[], H_PageIndLayout, oPageIndLayout27);

    CC27_HOOK(gH_ModTouchesBegan, cModView, @selector(touchesBegan:withEvent:), "v", (@[@"@", @"@"]), H_ModTouchesBegan, oModTouchesBegan27);
    CC27_HOOK(gH_ModTouchesEnded, cModView, @selector(touchesEnded:withEvent:), "v", (@[@"@", @"@"]), H_ModTouchesEnded, oModTouchesEnded27);
    CC27_HOOK(gH_ModTouchesCancelled, cModView, @selector(touchesCancelled:withEvent:), "v", (@[@"@", @"@"]), H_ModTouchesCancelled, oModTouchesCancelled27);

    CC27_HOOK(gH_CCUIButtonHighlight, cCCUIButton, @selector(setHighlighted:), "v", @[@"B"], H_CCUIButtonHighlight, oCCUIButtonHighlight27);
    CC27_HOOK(gH_TileHighlight, cTile, @selector(setHighlighted:), "v", @[@"B"], H_TileHighlight, oTileHighlight27);
    CC27_HOOK(gH_RoundHighlight, cRound, @selector(setHighlighted:), "v", @[@"B"], H_RoundHighlight, oRoundHighlight27);
    CC27_HOOK(gH_FocusBtnHighlight, cFocusBtn, @selector(setHighlighted:), "v", @[@"B"], H_FocusBtnHighlight, oFocusBtnHighlight27);
    CC27_HOOK(gH_AccHighlight, cAcc, @selector(setHighlighted:), "v", @[@"B"], H_AccHighlight, oAccHighlight27);
    CC27_HOOK(gH_PromSetSel, cProm, @selector(setSelected:), "v", @[@"B"], H_PromSetSel, oPromSetSel27);
    CC27_HOOK(gH_GalleryTileHighlight, cGalleryTile, sel_registerName("_setHighlighted:"), "v", @[@"B"], H_GalleryTileHighlight, oGalleryTileHighlight27);
    CC27_HOOK(gH_MediaRouteHighlight, cMediaRoute, @selector(setHighlighted:), "v", @[@"B"], H_MediaRouteHighlight, oMediaRouteHighlight27);

    CC27_HOOK(gH_EditBorderPulse, cEditBorder, sel_registerName("_addPulse"), "v", @[], H_EditBorderPulse, oEditBorderPulse27);
    CC27_HOOK(gH_EditBorderUpdate, cEditBorder, sel_registerName("updateModuleBounds:cornerRadius:"), "v", (@[@"{CGRect={CGPoint=dd}{CGSize=dd}}", @"d"]), H_EditBorderUpdate, oEditBorderUpdate27);

    CC27_HOOK(gH_ResizeInit, cResize, sel_registerName("initWithIconCornerRadius:"), "@", @[@"d"], H_ResizeInit, oResizeInit27);
    CC27_HOOK(gH_ResizeRadius, cResize, sel_registerName("setIconCornerRadius:"), "v", @[@"d"], H_ResizeRadius, oResizeRadius27);
    CC27_HOOK(gH_ResizeHighlight, cResize, @selector(setHighlighted:), "v", @[@"B"], H_ResizeHighlight, oResizeHighlight27);

    CC27_HOOK(gH_SliderContinue, cSlider, @selector(continueTrackingWithTouch:withEvent:), "B", (@[@"@", @"@"]), H_SliderContinue, oSliderContinue27);
    CC27_HOOK(gH_SliderEnd, cSlider, @selector(endTrackingWithTouch:withEvent:), "v", (@[@"@", @"@"]), H_SliderEnd, oSliderEnd27);
    CC27_HOOK(gH_SliderCancel, cSlider, @selector(cancelTrackingWithEvent:), "v", @[@"@"], H_SliderCancel, oSliderCancel27);
    CC27_HOOK(gH_SliderSetVal, cSlider, sel_registerName("setValue:"), "v", @[@"f"], H_SliderSetVal, oSliderSetVal27);

    if (cShell && cPageCtrl && cModView && cCCUIButton && cSlider) {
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
