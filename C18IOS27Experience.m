#import "C18IOS27Experience.h"
#import "C18HookRuntime.h"
#import "C18Five.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>

extern void MSHookMessageEx(Class, SEL, IMP, IMP *);

// iOS 27.3 (24C5058a) Firmware-Extracted Physics & UI Constants
// From CCUIFluidPagingSettings, CCUIControlResizingSettings, CCUIEditingSettings
static const CGFloat kCC27ScrollDamping = 0.70;
static const CGFloat kCC27ScrollResponse = 0.40;
static const CGFloat kCC27SettlingDamping = 0.80;
static const CGFloat kCC27SettlingResponse = 0.50;
static const CGFloat kCC27StretchDamping = 0.75;
static const CGFloat kCC27StretchResponse = 0.35;
static const CGFloat kCC27VelocityForMaxStretch = 1000.0;
static const CGFloat kCC27MaxModuleStretchScale = 0.05;
static const CGFloat kCC27MaxModuleSpreadDistance = 5.0;
static const CGFloat kCC27OversizeRubberband = 24.0;
static const CGFloat kCC27EditPulseWidth = 3.0;
static const CGFloat kCC27EditPulseDuration = 0.70;
static const CGFloat kCC27EditPulseMinAlpha = 0.08;

static char kCC27GlassPillKey;
static char kCC27GlassChromeKey;
static char kCC27ResizeRimKey;
static char kCC27ElasticTrackKey;
static char kCC27ScrollStateKey;
static char kCC27SliderLastValKey;
static char kCC27SliderExtremeCountKey;

static BOOL gExpHooksFullyInstalled = NO;
static BOOL gExpRetryScheduled = NO;
static int gExpRetryCount = 0;

// Hook installation guards (strict one-time protection)
static BOOL gH_ShellPresent, gH_ShellDismiss, gH_ShellLayout;
static BOOL gH_ScrollDidScroll, gH_ScrollWillEnd, gH_ScrollEndDecel, gH_ScrollEndDrag;
static BOOL gH_PageCtrlLayout, gH_PageCtrlSetCur, gH_PageCtrlSetDisp, gH_PageCtrlSetScrub, gH_PageCtrlSetState;
static BOOL gH_PageIndSetActive, gH_PageIndVibrant, gH_PageIndLayout;
static BOOL gH_AccLayout, gH_AccHighlight;
static BOOL gH_PromLayout, gH_PromUpdateStyle, gH_PromSetSel;
static BOOL gH_TileHighlight, gH_TileLayout;
static BOOL gH_RoundHighlight, gH_RoundState, gH_RoundLayout;
static BOOL gH_FocusBtnHighlight, gH_FocusBtnOn, gH_FocusBtnLayout;
static BOOL gH_FocusTileLayout, gH_FocusViewLayout;
static BOOL gH_BtnModUpdateApp, gH_BtnModLayout;
static BOOL gH_EditBorderPulse, gH_EditBorderUpdate;
static BOOL gH_ResizeInit, gH_ResizeRadius, gH_ResizeHighlight;
static BOOL gH_EmptyCellInit, gH_EmptyCellLayout;
static BOOL gH_GalleryLayout, gH_GalleryTileLayout, gH_GalleryTileHighlight;
static BOOL gH_AVHeaderLayout;
static BOOL gH_MediaRouteLayout, gH_MediaRouteHighlight;
static BOOL gH_NowPlayingLayout;
static BOOL gH_SliderSetVal, gH_SliderLayout;
static BOOL gH_BrightLayout, gH_VolLayout;

// Original IMP slots
static IMP oShellPresent27, oShellDismiss27, oShellLayout27;
static IMP oScrollDidScroll27, oScrollWillEnd27, oScrollEndDecel27, oScrollEndDrag27;
static IMP oPageCtrlLayout27, oPageCtrlSetCur27, oPageCtrlSetDisp27, oPageCtrlSetScrub27, oPageCtrlSetState27;
static IMP oPageIndSetActive27, oPageIndVibrant27, oPageIndLayout27;
static IMP oAccLayout27, oAccHighlight27;
static IMP oPromLayout27, oPromUpdateStyle27, oPromSetSel27;
static IMP oTileHighlight27, oTileLayout27;
static IMP oRoundHighlight27, oRoundState27, oRoundLayout27;
static IMP oFocusBtnHighlight27, oFocusBtnOn27, oFocusBtnLayout27;
static IMP oFocusTileLayout27, oFocusViewLayout27;
static IMP oBtnModUpdateApp27, oBtnModLayout27;
static IMP oEditBorderPulse27, oEditBorderUpdate27;
static IMP oResizeInit27, oResizeRadius27, oResizeHighlight27;
static IMP oEmptyCellInit27, oEmptyCellLayout27;
static IMP oGalleryLayout27, oGalleryTileLayout27, oGalleryTileHighlight27;
static IMP oAVHeaderLayout27;
static IMP oMediaRouteLayout27, oMediaRouteHighlight27;
static IMP oNowPlayingLayout27;
static IMP oSliderSetVal27, oSliderLayout27;
static IMP oBrightLayout27, oVolLayout27;

@interface C18ExpScrollState : NSObject
@property (nonatomic) CGFloat lastOffsetY;
@property (nonatomic) CFTimeInterval lastTimestamp;
@property (nonatomic) CGFloat smoothedVelocity;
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
static void C18ExpApplyContentShadow(UIView *view, BOOL enabled);
static UIView *C18ExpEnsureGlassBacking(UIView *host, CGFloat cornerRadius, BOOL isPill, BOOL circular, CGFloat borderAlpha);
static void C18ExpAnimateSpringPress(UIView *view, BOOL highlighted, CGFloat pressedScale);
static void C18ExpConfigureScrollView(UIScrollView *sv);
static void C18ExpApplyScrollStretch(id shell, UIScrollView *sv, CGFloat velocityY, CGFloat overscrollY);
static void C18ExpSettleScrollStretch(id shell, BOOL animated, CGFloat damping, CGFloat response);
static void C18ExpUpdatePageControlGlass(UIView *pageControl, BOOL animated);
static void C18ExpStylePageIndicator(UIView *indicator);
static void C18ExpStyleHeaderButton(UIView *button, BOOL isProminent);
static void C18ExpStyleSelectedBackground(UIView *bg, BOOL active, BOOL circular);
static void C18ExpStyleEditBorder(UIView *borderView);
static void C18ExpStyleResizeHandle(UIView *handle);
static void C18ExpStyleEmptyCell(UIView *cell);
static void C18ExpStyleGalleryCard(UIView *tileView);
static void C18ExpStyleAVHeader(UIView *headerView);
static void C18ExpStyleMediaRoute(UIView *routeBtn);
static void C18ExpStyleNowPlaying(UIView *npView);
static void C18ExpApplySliderElastic(UIView *slider, float value, BOOL fromLayout);
static void C18ExpInstallAllHooks(void);

// Hook function forward declarations
static void H_ShellPresent(id self, SEL cmd);
static void H_ShellDismiss(id self, SEL cmd);
static void H_ShellLayout(id self, SEL cmd);
static void H_ScrollDidScroll(id self, SEL cmd, UIScrollView *sv);
static void H_ScrollWillEnd(id self, SEL cmd, UIScrollView *sv, CGPoint velocity, CGPoint *targetOffset);
static void H_ScrollEndDecel(id self, SEL cmd, UIScrollView *sv);
static void H_ScrollEndDrag(id self, SEL cmd, UIScrollView *sv, BOOL decelerate);
static void H_PageCtrlLayout(id self, SEL cmd);
static void H_PageCtrlSetCur(id self, SEL cmd, NSInteger page);
static void H_PageCtrlSetDisp(id self, SEL cmd, NSInteger page);
static void H_PageCtrlSetScrub(id self, SEL cmd, BOOL scrubbing);
static void H_PageCtrlSetState(id self, SEL cmd, NSInteger state);
static void H_PageIndSetActive(id self, SEL cmd, BOOL active);
static void H_PageIndVibrant(id self, SEL cmd);
static void H_PageIndLayout(id self, SEL cmd);
static void H_AccLayout(id self, SEL cmd);
static void H_AccHighlight(id self, SEL cmd, BOOL highlighted);
static void H_PromLayout(id self, SEL cmd);
static void H_PromUpdateStyle(id self, SEL cmd);
static void H_PromSetSel(id self, SEL cmd, BOOL selected);
static void H_TileHighlight(id self, SEL cmd, BOOL highlighted);
static void H_TileLayout(id self, SEL cmd);
static void H_RoundHighlight(id self, SEL cmd, BOOL highlighted);
static void H_RoundState(id self, SEL cmd, BOOL animated);
static void H_RoundLayout(id self, SEL cmd);
static void H_FocusBtnHighlight(id self, SEL cmd, BOOL highlighted);
static void H_FocusBtnOn(id self, SEL cmd, BOOL on, BOOL animated);
static void H_FocusBtnLayout(id self, SEL cmd);
static void H_FocusTileLayout(id self, SEL cmd);
static void H_FocusViewLayout(id self, SEL cmd);
static void H_BtnModUpdateApp(id self, SEL cmd);
static void H_BtnModLayout(id self, SEL cmd);
static void H_EditBorderPulse(id self, SEL cmd);
static void H_EditBorderUpdate(id self, SEL cmd, CGRect bounds, CGFloat radius);
static id H_ResizeInit(id self, SEL cmd, CGFloat radius);
static void H_ResizeRadius(id self, SEL cmd, CGFloat radius);
static void H_ResizeHighlight(id self, SEL cmd, BOOL highlighted);
static id H_EmptyCellInit(id self, SEL cmd, CGRect frame);
static void H_EmptyCellLayout(id self, SEL cmd);
static void H_GalleryLayout(id self, SEL cmd);
static void H_GalleryTileLayout(id self, SEL cmd);
static void H_GalleryTileHighlight(id self, SEL cmd, BOOL highlighted);
static void H_AVHeaderLayout(id self, SEL cmd);
static void H_MediaRouteLayout(id self, SEL cmd);
static void H_MediaRouteHighlight(id self, SEL cmd, BOOL highlighted);
static void H_NowPlayingLayout(id self, SEL cmd);
static void H_SliderSetVal(id self, SEL cmd, float value);
static void H_SliderLayout(id self, SEL cmd);
static void H_BrightLayout(id self, SEL cmd);
static void H_VolLayout(id self, SEL cmd);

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

static void C18ExpApplyContentShadow(UIView *view, BOOL enabled) {
    if (![view isKindOfClass:UIView.class]) return;
    CALayer *layer = view.layer;
    if (!layer) return;
    if (enabled) {
        layer.shadowColor = UIColor.blackColor.CGColor;
        layer.shadowOpacity = 0.24f;
        layer.shadowRadius = 2.5;
        layer.shadowOffset = CGSizeMake(0.0, 1.0);
    } else if (layer.shadowOpacity > 0.0f) {
        layer.shadowOpacity = 0.0f;
    }
}

static UIView *C18ExpEnsureGlassBacking(UIView *host, CGFloat cornerRadius, BOOL isPill, BOOL circular, CGFloat borderAlpha) {
    if (![host isKindOfClass:UIView.class]) return nil;
    CGRect b = host.bounds;
    if (!isfinite(b.size.width) || !isfinite(b.size.height) || b.size.width < 8.0 || b.size.height < 8.0) {
        return nil;
    }
    UIVisualEffectView *glass = objc_getAssociatedObject(host, &kCC27GlassChromeKey);
    BOOL dark = C18ExpIsDark(host);
    if (!glass || glass.superview != host) {
        UIBlurEffectStyle st = dark ? UIBlurEffectStyleSystemUltraThinMaterialDark : UIBlurEffectStyleSystemUltraThinMaterialLight;
        glass = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:st]];
        glass.userInteractionEnabled = NO;
        glass.clipsToBounds = YES;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        objc_setAssociatedObject(host, &kCC27GlassChromeKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [host insertSubview:glass atIndex:0];
    }
    CGFloat r = circular ? (MIN(b.size.width, b.size.height) * 0.5) : (isPill ? MIN(b.size.width, b.size.height) * 0.5 : cornerRadius);
    if (!CGRectEqualToRect(glass.frame, b)) {
        glass.frame = b;
    }
    glass.layer.cornerRadius = r;
    glass.layer.cornerCurve = circular ? kCACornerCurveCircular : kCACornerCurveContinuous;
    glass.contentView.backgroundColor = dark
        ? [UIColor colorWithWhite:1.0 alpha:0.12]
        : [UIColor colorWithWhite:1.0 alpha:0.20];
    glass.layer.borderWidth = 0.75;
    glass.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:borderAlpha].CGColor;
    if (host.subviews.firstObject != glass) {
        [host sendSubviewToBack:glass];
    }
    return glass;
}

static void C18ExpAnimateSpringPress(UIView *view, BOOL highlighted, CGFloat pressedScale) {
    if (!NSThread.isMainThread || ![view isKindOfClass:UIView.class] || !view.window) return;
    id shell = C18FiveLiveShell();
    if (C18ExpShellIsEditing(shell)) return;
    CGAffineTransform target = highlighted ? CGAffineTransformMakeScale(pressedScale, pressedScale) : CGAffineTransformIdentity;
    CGFloat damping = highlighted ? 0.78 : 0.62;
    CGFloat duration = highlighted ? 0.22 : 0.38;
    [UIView animateWithDuration:duration
                          delay:0.0
         usingSpringWithDamping:damping
          initialSpringVelocity:highlighted ? 0.0 : 0.35
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         view.transform = target;
                     }
                     completion:nil];
}

#pragma mark - Item 2: Fluid Paging Physics & Elastic Overstretch

static void C18ExpConfigureScrollView(UIScrollView *sv) {
    if (![sv isKindOfClass:UIScrollView.class]) return;
    if (!sv.bounces) sv.bounces = YES;
    if (!sv.alwaysBounceVertical) sv.alwaysBounceVertical = YES;
}

static void C18ExpApplyScrollStretch(id shell, UIScrollView *sv, CGFloat velocityY, CGFloat overscrollY) {
    if (!NSThread.isMainThread || !shell || !sv) return;
    if (C18ExpShellIsEditing(shell) || C18ExpShellIsExpanded(shell)) {
        C18ExpSettleScrollStretch(shell, NO, kCC27StretchDamping, kCC27StretchResponse);
        return;
    }
    NSArray *pages = C18ExpIvar(shell, "_pageViews");
    if (![pages isKindOfClass:NSArray.class] || !pages.count) return;

    CGFloat velNorm = C18ExpClamp(velocityY / kCC27VelocityForMaxStretch, -1.0, 1.0);
    CGFloat rubNorm = C18ExpRubberband(overscrollY, kCC27OversizeRubberband);
    CGFloat norm = C18ExpClamp(velNorm * 0.72 + rubNorm * 0.85, -1.0, 1.0);

    C18ExpScrollState *st = objc_getAssociatedObject(shell, &kCC27ScrollStateKey);
    if (!st) {
        st = [C18ExpScrollState new];
        objc_setAssociatedObject(shell, &kCC27ScrollStateKey, st, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (fabs(norm) < 0.015) {
        if (st.stretched) {
            C18ExpSettleScrollStretch(shell, YES, kCC27StretchDamping, kCC27StretchResponse);
        }
        return;
    }
    st.stretched = YES;

    CGFloat absN = fabs(norm);
    CGFloat scaleY = 1.0 + absN * kCC27MaxModuleStretchScale;
    CGFloat scaleX = 1.0 - absN * (kCC27MaxModuleStretchScale * 0.30);
    CGRect visRect = CGRectInset(sv.bounds, 0.0, -sv.bounds.size.height * 0.25);
    CGFloat midY = CGRectGetMidY(sv.bounds);
    CGFloat halfH = MAX(sv.bounds.size.height * 0.5, 1.0);

    for (UIView *pageView in pages) {
        if (![pageView isKindOfClass:UIView.class] || pageView.hidden) continue;
        if (!CGRectIntersectsRect(pageView.frame, visRect)) continue;
        for (UIView *sub in pageView.subviews) {
            if (!sub || sub.hidden) continue;
            UIView *tc = C18ExpIvar(sub, "_transformContainer");
            UIView *target = [tc isKindOfClass:UIView.class] ? tc : sub;
            CGFloat relY = (CGRectGetMidY(sub.frame) + pageView.frame.origin.y - midY) / halfH;
            CGFloat spreadY = relY * norm * kCC27MaxModuleSpreadDistance * 1.4;
            CGAffineTransform t = CGAffineTransformMakeTranslation(0.0, spreadY);
            t = CGAffineTransformScale(t, scaleX, scaleY);
            target.transform = t;
            objc_setAssociatedObject(target, &kCC27ElasticTrackKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static void C18ExpSettleScrollStretch(id shell, BOOL animated, CGFloat damping, CGFloat response) {
    if (!NSThread.isMainThread || !shell) return;
    C18ExpScrollState *st = objc_getAssociatedObject(shell, &kCC27ScrollStateKey);
    if (st) {
        st.stretched = NO;
        st.smoothedVelocity = 0.0;
    }
    NSArray *pages = C18ExpIvar(shell, "_pageViews");
    if (![pages isKindOfClass:NSArray.class]) return;
    NSMutableArray<UIView *> *dirty = [NSMutableArray array];
    for (UIView *pageView in pages) {
        if (![pageView isKindOfClass:UIView.class]) continue;
        for (UIView *sub in pageView.subviews) {
            UIView *tc = C18ExpIvar(sub, "_transformContainer");
            UIView *target = [tc isKindOfClass:UIView.class] ? tc : sub;
            if (objc_getAssociatedObject(target, &kCC27ElasticTrackKey)) {
                [dirty addObject:target];
            }
        }
    }
    if (!dirty.count) return;
    void (^resetBlock)(void) = ^{
        for (UIView *v in dirty) {
            v.transform = CGAffineTransformIdentity;
            objc_setAssociatedObject(v, &kCC27ElasticTrackKey, nil, OBJC_ASSOCIATION_ASSIGN);
        }
    };
    if (animated) {
        [UIView animateWithDuration:response
                              delay:0.0
             usingSpringWithDamping:damping
              initialSpringVelocity:0.25
                            options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                         animations:resetBlock
                         completion:nil];
    } else {
        resetBlock();
    }
}

#pragma mark - Item 3: 27.3 Side Page Indicator Glass Pill & Visibility

static void C18ExpStylePageIndicator(UIView *indicator) {
    if (!NSThread.isMainThread || ![indicator isKindOfClass:UIView.class]) return;
    BOOL active = C18FiveBool(indicator, sel_registerName("isActive"));
    UIImageView *iv = C18FiveObject(indicator, sel_registerName("imageView"));
    if (![iv isKindOfClass:UIImageView.class]) {
        iv = C18ExpIvar(indicator, "_imageView");
    }
    if ([iv isKindOfClass:UIImageView.class]) {
        // Clear dark/blackened vibrantColorMatrix filter from CC18 so unselected icons stay legible.
        if (iv.layer.filters.count > 0) iv.layer.filters = nil;
        if (iv.layer.compositingFilter) iv.layer.compositingFilter = nil;
        iv.tintColor = UIColor.whiteColor;
        iv.alpha = active ? 1.0 : 0.52;
        C18ExpApplyContentShadow(iv, YES);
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

    // 27.3 CurrentPageIndicatorBackgroundView: circular/capsule liquid glass lens behind active indicator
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
        pill.layer.borderWidth = 0.75;
        objc_setAssociatedObject(pageControl, &kCC27GlassPillKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [container insertSubview:pill atIndex:0];
        pill.frame = pillFrame;
        pill.layer.cornerRadius = MIN(pillFrame.size.width, pillFrame.size.height) * 0.5;
    }
    if (container.subviews.firstObject != pill) {
        [container sendSubviewToBack:pill];
    }

    UIColor *fillCol = scrubbing
        ? [UIColor colorWithWhite:1.0 alpha:(dark ? 0.24 : 0.34)]
        : [UIColor colorWithWhite:1.0 alpha:(dark ? 0.18 : 0.28)];
    CGColorRef borderCol = [UIColor colorWithWhite:1.0 alpha:(scrubbing ? 0.48 : 0.34)].CGColor;
    CGFloat targetRadius = MIN(pillFrame.size.width, pillFrame.size.height) * 0.5;

    void (^applyFrame)(void) = ^{
        pill.frame = pillFrame;
        pill.layer.cornerRadius = targetRadius;
        pill.contentView.backgroundColor = fillCol;
        pill.layer.borderColor = borderCol;
    };

    if (animated && pill.window) {
        [UIView animateWithDuration:kCC27ScrollResponse
                              delay:0.0
             usingSpringWithDamping:kCC27ScrollDamping
              initialSpringVelocity:0.30
                            options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                         animations:applyFrame
                         completion:nil];
    } else {
        applyFrame();
    }
}

#pragma mark - Item 4, 6, 7, 8, 9, 10: 27.3 Glass Chrome, Shadows, Editing & Media

static void C18ExpStyleHeaderButton(UIView *button, BOOL isProminent) {
    if (!NSThread.isMainThread || ![button isKindOfClass:UIView.class]) return;
    CGRect b = button.bounds;
    if (b.size.width < 16.0 || b.size.height < 16.0) return;
    BOOL circular = fabs(b.size.width - b.size.height) <= 4.0;
    C18ExpEnsureGlassBacking(button, 0.0, YES, circular, 0.38);
    if (isProminent) {
        UIView *glyph = C18ExpIvar(button, "_glyphView");
        C18ExpApplyContentShadow(glyph ?: button, YES);
    } else if ([button isKindOfClass:UIButton.class]) {
        UIButton *btn = (UIButton *)button;
        C18ExpApplyContentShadow(btn.imageView ?: btn, YES);
    }
}

static void C18ExpStyleSelectedBackground(UIView *bg, BOOL active, BOOL circular) {
    if (!NSThread.isMainThread || ![bg isKindOfClass:UIView.class]) return;
    if (active) {
        // 27.3 active toggle glass: crisp luminous translucent white instead of flat opaque sticker
        if (bg.alpha > 0.92) bg.alpha = 0.88;
        bg.layer.borderWidth = 0.75;
        bg.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.62].CGColor;
        bg.layer.cornerCurve = circular ? kCACornerCurveCircular : kCACornerCurveContinuous;
    } else {
        bg.layer.borderWidth = 0.0;
        bg.layer.borderColor = NULL;
    }
}

static void C18ExpStyleEditBorder(UIView *borderView) {
    if (!NSThread.isMainThread || ![borderView isKindOfClass:UIView.class]) return;
    // Align with 27.3 CCUIEditingSettings: pulsingBorderWidth=3.0, pulseDuration=0.7, minAlpha=0.08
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
    // Never mutate handle.center (managed strictly by C18GlassEditHandle.inc).
    BOOL dark = C18ExpIsDark(handle);
    BOOL hi = C18FiveBool(handle, sel_registerName("highlighted")) || C18FiveBool(handle, @selector(isHighlighted));
    UIView *material = C18ExpIvar(handle, "_material");
    if ([material isKindOfClass:UIView.class]) {
        material.alpha = hi ? 0.90 : 0.72;
    }
    UIView *whiteTint = C18ExpIvar(handle, "_whiteTint");
    if ([whiteTint isKindOfClass:UIView.class]) {
        whiteTint.alpha = hi ? 0.62 : (dark ? 0.26 : 0.34);
    }
    UIView *content = C18ExpIvar(handle, "_content");
    id shapeObj = C18ExpIvar(handle, "_shape");
    if ([content isKindOfClass:UIView.class] && [shapeObj isKindOfClass:CAShapeLayer.class]) {
        CAShapeLayer *shape = (CAShapeLayer *)shapeObj;
        CAShapeLayer *rim = objc_getAssociatedObject(handle, &kCC27ResizeRimKey);
        if (!rim || rim.superlayer != content.layer) {
            rim = [CAShapeLayer layer];
            rim.fillColor = NULL;
            rim.lineCap = kCALineCapRound;
            rim.lineJoin = kCALineJoinRound;
            objc_setAssociatedObject(handle, &kCC27ResizeRimKey, rim, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [content.layer addSublayer:rim];
        }
        rim.frame = content.bounds;
        rim.path = shape.path;
        rim.lineWidth = hi ? 1.5 : 1.15;
        rim.strokeColor = [UIColor colorWithWhite:1.0 alpha:(hi ? 0.92 : (dark ? 0.68 : 0.78))].CGColor;
    }
    C18ExpApplyContentShadow(handle, YES);
}

static void C18ExpStyleEmptyCell(UIView *cell) {
    if (!NSThread.isMainThread || ![cell isKindOfClass:UIView.class]) return;
    CGRect b = cell.bounds;
    if (b.size.width < 12.0 || b.size.height < 12.0) return;
    cell.layer.cornerCurve = kCACornerCurveContinuous;
    cell.layer.borderWidth = 1.0;
    cell.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.24].CGColor;
    if (!cell.backgroundColor || [cell.backgroundColor isEqual:UIColor.clearColor]) {
        cell.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    }
}

static void C18ExpStyleGalleryCard(UIView *tileView) {
    if (!NSThread.isMainThread || ![tileView isKindOfClass:UIView.class]) return;
    UIView *mod = C18ExpIvar(tileView, "_moduleView");
    UIView *target = [mod isKindOfClass:UIView.class] ? mod : tileView;
    if (target.bounds.size.width < 20.0 || target.bounds.size.height < 20.0) return;
    target.layer.cornerCurve = kCACornerCurveContinuous;
    if (target.layer.borderWidth < 0.4) {
        target.layer.borderWidth = 0.75;
        target.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.26].CGColor;
    }
}

static void C18ExpStyleAVHeader(UIView *headerView) {
    if (!NSThread.isMainThread || ![headerView isKindOfClass:UIView.class]) return;
    CGRect b = headerView.bounds;
    if (b.size.width < 32.0 || b.size.height < 16.0) return;
    C18ExpEnsureGlassBacking(headerView, 0.0, YES, NO, 0.30);
    UIView *img = C18ExpIvar(headerView, "_imageView");
    UIView *title = C18ExpIvar(headerView, "_titleLabel");
    UIView *trailing = C18ExpIvar(headerView, "_trailingLabel");
    C18ExpApplyContentShadow(img, YES);
    C18ExpApplyContentShadow(title, YES);
    C18ExpApplyContentShadow(trailing, YES);
}

static void C18ExpStyleMediaRoute(UIView *routeBtn) {
    if (!NSThread.isMainThread || ![routeBtn isKindOfClass:UIView.class]) return;
    CGRect b = routeBtn.bounds;
    if (b.size.width < 16.0 || b.size.height < 16.0) return;
    BOOL circular = fabs(b.size.width - b.size.height) <= 4.0;
    UIView *bg = C18ExpIvar(routeBtn, "_background");
    if ([bg isKindOfClass:UIView.class]) {
        bg.layer.cornerCurve = circular ? kCACornerCurveCircular : kCACornerCurveContinuous;
        bg.layer.borderWidth = 0.75;
        bg.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.32].CGColor;
    } else {
        C18ExpEnsureGlassBacking(routeBtn, 0.0, YES, circular, 0.32);
    }
    UIView *iv = C18ExpIvar(routeBtn, "_imageView");
    UIView *lbl = C18ExpIvar(routeBtn, "_label");
    C18ExpApplyContentShadow(iv, YES);
    C18ExpApplyContentShadow(lbl, YES);
}

static void C18ExpStyleNowPlaying(UIView *npView) {
    if (!NSThread.isMainThread || ![npView isKindOfClass:UIView.class]) return;
    UIView *routing = C18ExpIvar(npView, "_routing");
    if ([routing isKindOfClass:UIView.class] && !routing.hidden && routing.bounds.size.width > 40.0) {
        routing.layer.cornerCurve = kCACornerCurveContinuous;
        routing.layer.borderWidth = 0.75;
        routing.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.26].CGColor;
    }
    UIView *upper = C18ExpIvar(npView, "_upperRoute");
    UIView *lower = C18ExpIvar(npView, "_lowerRoute");
    if ([upper isKindOfClass:UIView.class]) C18ExpStyleMediaRoute(upper);
    if ([lower isKindOfClass:UIView.class]) C18ExpStyleMediaRoute(lower);
}

static void C18ExpApplySliderElastic(UIView *slider, float value, BOOL fromLayout) {
    if (!NSThread.isMainThread || ![slider isKindOfClass:UIView.class] || !slider.window) return;
    id shell = C18FiveLiveShell();
    if (C18ExpShellIsEditing(shell)) return;
    if (fromLayout) return;

    if ([slider isKindOfClass:UIControl.class] && ![(UIControl *)slider isTracking]) {
        objc_setAssociatedObject(slider, &kCC27SliderLastValKey, @(value), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(slider, &kCC27SliderExtremeCountKey, @(0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!CGAffineTransformIsIdentity(slider.transform)) {
            [UIView animateWithDuration:kCC27StretchResponse
                                  delay:0.0
                 usingSpringWithDamping:kCC27ScrollDamping
                  initialSpringVelocity:0.3
                                options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                             animations:^{ slider.transform = CGAffineTransformIdentity; }
                             completion:nil];
        }
        return;
    }

    NSNumber *prevNum = objc_getAssociatedObject(slider, &kCC27SliderLastValKey);
    objc_setAssociatedObject(slider, &kCC27SliderLastValKey, @(value), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!prevNum) return;

    BOOL atTop = (value >= 0.998f && prevNum.floatValue >= 0.995f);
    BOOL atBot = (value <= 0.002f && prevNum.floatValue <= 0.005f);
    NSNumber *cntNum = objc_getAssociatedObject(slider, &kCC27SliderExtremeCountKey);
    NSInteger cnt = cntNum ? cntNum.integerValue : 0;

    if (!atTop && !atBot) {
        if (cnt > 0) {
            objc_setAssociatedObject(slider, &kCC27SliderExtremeCountKey, @(0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (!CGAffineTransformIsIdentity(slider.transform)) {
                [UIView animateWithDuration:kCC27StretchResponse
                                      delay:0.0
                     usingSpringWithDamping:kCC27ScrollDamping
                      initialSpringVelocity:0.3
                                    options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                                 animations:^{ slider.transform = CGAffineTransformIdentity; }
                                 completion:nil];
            }
        }
        return;
    }

    cnt = MIN(cnt + 1, 6);
    objc_setAssociatedObject(slider, &kCC27SliderExtremeCountKey, @(cnt), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat rub = C18ExpRubberband((CGFloat)cnt * 4.5, kCC27OversizeRubberband);
    BOOL horizontal = (slider.bounds.size.width > slider.bounds.size.height * 1.15);
    CGFloat sx = horizontal ? (1.0 + rub * 0.04) : (1.0 - rub * 0.022);
    CGFloat sy = horizontal ? (1.0 - rub * 0.022) : (1.0 + rub * 0.04);
    CGFloat dir = atTop ? (horizontal ? 1.0 : -1.0) : (horizontal ? -1.0 : 1.0);
    CGFloat shift = dir * rub * 3.2;
    CGAffineTransform t = CGAffineTransformMakeTranslation(horizontal ? shift : 0.0, horizontal ? 0.0 : shift);
    t = CGAffineTransformScale(t, sx, sy);

    [UIView animateWithDuration:0.18
                          delay:0.0
         usingSpringWithDamping:0.80
          initialSpringVelocity:0.0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ slider.transform = t; }
                     completion:^(BOOL finished) {
                         if (!finished) return;
                         dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(160 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                             if (CGAffineTransformIsIdentity(slider.transform)) return;
                             [UIView animateWithDuration:kCC27StretchResponse
                                                   delay:0.0
                                  usingSpringWithDamping:kCC27ScrollDamping
                                   initialSpringVelocity:0.25
                                                 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                                              animations:^{ slider.transform = CGAffineTransformIdentity; }
                                              completion:nil];
                         });
                     }];
}

#pragma mark - Hook Implementations

static void H_ShellPresent(id self, SEL cmd) {
    if (oShellPresent27) ((void(*)(id, SEL))oShellPresent27)(self, cmd);
    UIScrollView *sv = C18ExpIvar(self, "_scroll");
    C18ExpConfigureScrollView(sv);
    UIView *pc = C18ExpIvar(self, "_pageControl");
    if ([pc isKindOfClass:UIView.class]) C18ExpUpdatePageControlGlass(pc, NO);
    UIView *addBtn = C18ExpIvar(self, "_addButton");
    if ([addBtn isKindOfClass:UIView.class]) C18ExpStyleHeaderButton(addBtn, NO);
}

static void H_ShellDismiss(id self, SEL cmd) {
    C18ExpSettleScrollStretch(self, NO, kCC27StretchDamping, kCC27StretchResponse);
    if (oShellDismiss27) ((void(*)(id, SEL))oShellDismiss27)(self, cmd);
}

static void H_ShellLayout(id self, SEL cmd) {
    if (oShellLayout27) ((void(*)(id, SEL))oShellLayout27)(self, cmd);
    UIScrollView *sv = C18ExpIvar(self, "_scroll");
    C18ExpConfigureScrollView(sv);
    UIView *pc = C18ExpIvar(self, "_pageControl");
    if ([pc isKindOfClass:UIView.class]) C18ExpUpdatePageControlGlass(pc, NO);
    UIView *addBtn = C18ExpIvar(self, "_addButton");
    if ([addBtn isKindOfClass:UIView.class]) C18ExpStyleHeaderButton(addBtn, NO);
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
        st.smoothedVelocity = st.smoothedVelocity * 0.55 + instVel * 0.45;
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
    } else if (st.stretched && fabs(st.smoothedVelocity) < 80.0) {
        C18ExpSettleScrollStretch(self, YES, kCC27SettlingDamping, kCC27SettlingResponse);
    }
}

static void H_ScrollWillEnd(id self, SEL cmd, UIScrollView *sv, CGPoint velocity, CGPoint *targetOffset) {
    if (oScrollWillEnd27) ((void(*)(id, SEL, id, CGPoint, CGPoint *))oScrollWillEnd27)(self, cmd, sv, velocity, targetOffset);
    C18ExpSettleScrollStretch(self, YES, kCC27ScrollDamping, kCC27ScrollResponse);
}

static void H_ScrollEndDecel(id self, SEL cmd, UIScrollView *sv) {
    if (oScrollEndDecel27) ((void(*)(id, SEL, id))oScrollEndDecel27)(self, cmd, sv);
    C18ExpSettleScrollStretch(self, YES, kCC27SettlingDamping, kCC27SettlingResponse);
}

static void H_ScrollEndDrag(id self, SEL cmd, UIScrollView *sv, BOOL decelerate) {
    if (oScrollEndDrag27) ((void(*)(id, SEL, id, BOOL))oScrollEndDrag27)(self, cmd, sv, decelerate);
    if (!decelerate) {
        C18ExpSettleScrollStretch(self, YES, kCC27SettlingDamping, kCC27SettlingResponse);
    }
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

static void H_AccLayout(id self, SEL cmd) {
    if (oAccLayout27) ((void(*)(id, SEL))oAccLayout27)(self, cmd);
    C18ExpStyleHeaderButton((UIView *)self, NO);
}

static void H_AccHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oAccHighlight27) ((void(*)(id, SEL, BOOL))oAccHighlight27)(self, cmd, highlighted);
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.90);
}

static void H_PromLayout(id self, SEL cmd) {
    if (oPromLayout27) ((void(*)(id, SEL))oPromLayout27)(self, cmd);
    C18ExpStyleHeaderButton((UIView *)self, YES);
}

static void H_PromUpdateStyle(id self, SEL cmd) {
    if (oPromUpdateStyle27) ((void(*)(id, SEL))oPromUpdateStyle27)(self, cmd);
    C18ExpStyleHeaderButton((UIView *)self, YES);
}

static void H_PromSetSel(id self, SEL cmd, BOOL selected) {
    if (oPromSetSel27) ((void(*)(id, SEL, BOOL))oPromSetSel27)(self, cmd, selected);
    C18ExpAnimateSpringPress((UIView *)self, selected, 0.91);
}

static void H_TileHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oTileHighlight27) ((void(*)(id, SEL, BOOL))oTileHighlight27)(self, cmd, highlighted);
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.94);
}

static void H_TileLayout(id self, SEL cmd) {
    if (oTileLayout27) ((void(*)(id, SEL))oTileLayout27)(self, cmd);
    UIView *title = C18ExpIvar(self, "_titleLabel");
    UIView *sub = C18ExpIvar(self, "_subtitleLabel");
    UIView *gw = C18ExpIvar(self, "_glyphWrapper");
    BOOL lightBg = NO;
    UIView *btn = C18ExpIvar(self, "_button");
    if ([btn isKindOfClass:UIControl.class]) lightBg = [(UIControl *)btn isSelected];
    C18ExpApplyContentShadow(title, !lightBg);
    C18ExpApplyContentShadow(sub, !lightBg);
    C18ExpApplyContentShadow(gw, !lightBg);
}

static void H_RoundHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oRoundHighlight27) ((void(*)(id, SEL, BOOL))oRoundHighlight27)(self, cmd, highlighted);
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.92);
}

static void H_RoundState(id self, SEL cmd, BOOL animated) {
    if (oRoundState27) ((void(*)(id, SEL, BOOL))oRoundState27)(self, cmd, animated);
    BOOL sel = [(UIControl *)self isSelected];
    UIView *selBg = C18ExpIvar(self, "_selectedBackground");
    C18ExpStyleSelectedBackground(selBg, sel, YES);
}

static void H_RoundLayout(id self, SEL cmd) {
    if (oRoundLayout27) ((void(*)(id, SEL))oRoundLayout27)(self, cmd);
    BOOL sel = [(UIControl *)self isSelected];
    UIView *selBg = C18ExpIvar(self, "_selectedBackground");
    C18ExpStyleSelectedBackground(selBg, sel, YES);
    UIView *gv = C18ExpIvar(self, "_glyphView");
    C18ExpApplyContentShadow(gv, !sel);
}

static void H_FocusBtnHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oFocusBtnHighlight27) ((void(*)(id, SEL, BOOL))oFocusBtnHighlight27)(self, cmd, highlighted);
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.93);
}

static void H_FocusBtnOn(id self, SEL cmd, BOOL on, BOOL animated) {
    if (oFocusBtnOn27) ((void(*)(id, SEL, BOOL, BOOL))oFocusBtnOn27)(self, cmd, on, animated);
    UIView *selBg = C18ExpIvar(self, "_selectedBackground");
    C18ExpStyleSelectedBackground(selBg, on, YES);
}

static void H_FocusBtnLayout(id self, SEL cmd) {
    if (oFocusBtnLayout27) ((void(*)(id, SEL))oFocusBtnLayout27)(self, cmd);
    UIView *selBg = C18ExpIvar(self, "_selectedBackground");
    BOOL on = selBg && !selBg.hidden && selBg.alpha > 0.1;
    C18ExpStyleSelectedBackground(selBg, on, YES);
}

static void H_FocusTileLayout(id self, SEL cmd) {
    if (oFocusTileLayout27) ((void(*)(id, SEL))oFocusTileLayout27)(self, cmd);
    UIView *title = C18ExpIvar(self, "_title");
    UIView *gw = C18ExpIvar(self, "_glyphWrapper");
    C18ExpApplyContentShadow(title, YES);
    C18ExpApplyContentShadow(gw, YES);
}

static void H_FocusViewLayout(id self, SEL cmd) {
    if (oFocusViewLayout27) ((void(*)(id, SEL))oFocusViewLayout27)(self, cmd);
    if (C18FiveBool(self, sel_registerName("isExpanded"))) {
        UIView *bg = C18ExpIvar(self, "_background");
        if ([bg isKindOfClass:UIView.class]) {
            bg.layer.cornerCurve = kCACornerCurveContinuous;
            bg.layer.borderWidth = 0.75;
            bg.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
        }
    }
}

static void H_BtnModUpdateApp(id self, SEL cmd) {
    if (oBtnModUpdateApp27) ((void(*)(id, SEL))oBtnModUpdateApp27)(self, cmd);
    UIView *title = C18ExpIvar(self, "_titleLabel");
    UIView *val = C18ExpIvar(self, "_valueLabel");
    UIView *platter = C18ExpIvar(self, "_platter");
    BOOL brightWhite = NO;
    if ([platter isKindOfClass:UIView.class] && !platter.hidden && platter.alpha > 0.5) {
        CGFloat w = 0, a = 0;
        if (platter.backgroundColor && [platter.backgroundColor getWhite:&w alpha:&a] && w > 0.85 && a > 0.8) {
            brightWhite = YES;
            C18ExpStyleSelectedBackground(platter, YES, NO);
        }
    }
    C18ExpApplyContentShadow(title, !brightWhite);
    C18ExpApplyContentShadow(val, !brightWhite);
}

static void H_BtnModLayout(id self, SEL cmd) {
    if (oBtnModLayout27) ((void(*)(id, SEL))oBtnModLayout27)(self, cmd);
    UIView *title = C18ExpIvar(self, "_titleLabel");
    UIView *val = C18ExpIvar(self, "_valueLabel");
    C18ExpApplyContentShadow(title, YES);
    C18ExpApplyContentShadow(val, YES);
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
    CGAffineTransform target = highlighted ? CGAffineTransformMakeScale(1.14, 1.14) : CGAffineTransformIdentity;
    [UIView animateWithDuration:highlighted ? 0.20 : 0.34
                          delay:0.0
         usingSpringWithDamping:0.66
          initialSpringVelocity:0.35
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ v.transform = target; }
                     completion:nil];
}

static id H_EmptyCellInit(id self, SEL cmd, CGRect frame) {
    id res = oEmptyCellInit27 ? ((id(*)(id, SEL, CGRect))oEmptyCellInit27)(self, cmd, frame) : self;
    C18ExpStyleEmptyCell((UIView *)res);
    return res;
}

static void H_EmptyCellLayout(id self, SEL cmd) {
    if (oEmptyCellLayout27) ((void(*)(id, SEL))oEmptyCellLayout27)(self, cmd);
    C18ExpStyleEmptyCell((UIView *)self);
}

static void H_GalleryLayout(id self, SEL cmd) {
    if (oGalleryLayout27) ((void(*)(id, SEL))oGalleryLayout27)(self, cmd);
    UIView *sheet = C18ExpIvar(self, "_sheet");
    if ([sheet isKindOfClass:UIView.class]) {
        sheet.layer.cornerCurve = kCACornerCurveContinuous;
        sheet.layer.borderWidth = 0.75;
        sheet.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.24].CGColor;
    }
}

static void H_GalleryTileLayout(id self, SEL cmd) {
    if (oGalleryTileLayout27) ((void(*)(id, SEL))oGalleryTileLayout27)(self, cmd);
    C18ExpStyleGalleryCard((UIView *)self);
}

static void H_GalleryTileHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oGalleryTileHighlight27) ((void(*)(id, SEL, BOOL))oGalleryTileHighlight27)(self, cmd, highlighted);
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.94);
}

static void H_AVHeaderLayout(id self, SEL cmd) {
    if (oAVHeaderLayout27) ((void(*)(id, SEL))oAVHeaderLayout27)(self, cmd);
    C18ExpStyleAVHeader((UIView *)self);
}

static void H_MediaRouteLayout(id self, SEL cmd) {
    if (oMediaRouteLayout27) ((void(*)(id, SEL))oMediaRouteLayout27)(self, cmd);
    C18ExpStyleMediaRoute((UIView *)self);
}

static void H_MediaRouteHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oMediaRouteHighlight27) ((void(*)(id, SEL, BOOL))oMediaRouteHighlight27)(self, cmd, highlighted);
    C18ExpAnimateSpringPress((UIView *)self, highlighted, 0.91);
}

static void H_NowPlayingLayout(id self, SEL cmd) {
    if (oNowPlayingLayout27) ((void(*)(id, SEL))oNowPlayingLayout27)(self, cmd);
    C18ExpStyleNowPlaying((UIView *)self);
}

static void H_SliderSetVal(id self, SEL cmd, float value) {
    if (oSliderSetVal27) ((void(*)(id, SEL, float))oSliderSetVal27)(self, cmd, value);
    C18ExpApplySliderElastic((UIView *)self, value, NO);
}

static void H_SliderLayout(id self, SEL cmd) {
    if (oSliderLayout27) ((void(*)(id, SEL))oSliderLayout27)(self, cmd);
    C18ExpApplySliderElastic((UIView *)self, 0.5f, YES);
}

static void H_BrightLayout(id self, SEL cmd) {
    if (oBrightLayout27) ((void(*)(id, SEL))oBrightLayout27)(self, cmd);
    UIView *slider = C18ExpIvar(self, "_slider");
    if ([slider isKindOfClass:UIView.class]) {
        slider.layer.cornerCurve = kCACornerCurveContinuous;
    }
}

static void H_VolLayout(id self, SEL cmd) {
    if (oVolLayout27) ((void(*)(id, SEL))oVolLayout27)(self, cmd);
    UIView *vol = C18ExpIvar(self, "_volumeView");
    if ([vol isKindOfClass:UIView.class]) {
        vol.layer.cornerCurve = kCACornerCurveContinuous;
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
    Class cAcc = objc_getClass("C18AccessoryButton");
    Class cProm = objc_getClass("C18ProminentButton");
    Class cTile = objc_getClass("C18Tile");
    Class cRound = objc_getClass("C18RoundButton");
    Class cFocusBtn = objc_getClass("C18FocusButton");
    Class cFocusTile = objc_getClass("C18FocusTile");
    Class cFocusView = objc_getClass("C18FocusView");
    Class cBtnMod = objc_getClass("C18ButtonModuleView");
    Class cEditBorder = objc_getClass("C18EditBorderView");
    Class cResize = objc_getClass("C18ResizeHandle");
    Class cEmptyCell = objc_getClass("C18EmptyCellView");
    Class cGallery = objc_getClass("C18ControlsGalleryViewController");
    Class cGalleryTile = objc_getClass("C18GalleryTileView");
    Class cAVHeader = objc_getClass("C18AVHeaderView");
    Class cMediaRoute = objc_getClass("C18MediaRouteButton");
    Class cNowPlaying = objc_getClass("C18NowPlayingView");
    Class cBright = objc_getClass("C18BrightnessView");
    Class cVol = objc_getClass("C18VolumeView");
    Class cSlider = objc_getClass("CCUIContinuousSliderView") ?: objc_getClass("CCUIBaseSliderView");

    CC27_HOOK(gH_ShellPresent, cShell, sel_registerName("overlayDidPresent"), "v", @[], H_ShellPresent, oShellPresent27);
    CC27_HOOK(gH_ShellDismiss, cShell, sel_registerName("overlayDidDismiss"), "v", @[], H_ShellDismiss, oShellDismiss27);
    CC27_HOOK(gH_ShellLayout, cShell, @selector(layout), "v", @[], H_ShellLayout, oShellLayout27);
    CC27_HOOK(gH_ScrollDidScroll, cShell, @selector(scrollViewDidScroll:), "v", @[@"@"], H_ScrollDidScroll, oScrollDidScroll27);
    CC27_HOOK(gH_ScrollWillEnd, cShell, @selector(scrollViewWillEndDragging:withVelocity:targetContentOffset:), "v", (@[@"@", @"{CGPoint=dd}", @"^{CGPoint=dd}"]), H_ScrollWillEnd, oScrollWillEnd27);
    CC27_HOOK(gH_ScrollEndDecel, cShell, @selector(scrollViewDidEndDecelerating:), "v", @[@"@"], H_ScrollEndDecel, oScrollEndDecel27);
    CC27_HOOK(gH_ScrollEndDrag, cShell, @selector(scrollViewDidEndDragging:willDecelerate:), "v", (@[@"@", @"B"]), H_ScrollEndDrag, oScrollEndDrag27);

    CC27_HOOK(gH_PageCtrlLayout, cPageCtrl, @selector(layoutSubviews), "v", @[], H_PageCtrlLayout, oPageCtrlLayout27);
    CC27_HOOK(gH_PageCtrlSetCur, cPageCtrl, sel_registerName("setCurrentPage:"), "v", @[@"q"], H_PageCtrlSetCur, oPageCtrlSetCur27);
    CC27_HOOK(gH_PageCtrlSetDisp, cPageCtrl, sel_registerName("_setDisplayedPage:"), "v", @[@"q"], H_PageCtrlSetDisp, oPageCtrlSetDisp27);
    CC27_HOOK(gH_PageCtrlSetScrub, cPageCtrl, sel_registerName("_setScrubbing:"), "v", @[@"B"], H_PageCtrlSetScrub, oPageCtrlSetScrub27);
    CC27_HOOK(gH_PageCtrlSetState, cPageCtrl, sel_registerName("setInteractionState:"), "v", @[@"q"], H_PageCtrlSetState, oPageCtrlSetState27);

    CC27_HOOK(gH_PageIndSetActive, cPageInd, sel_registerName("setActive:"), "v", @[@"B"], H_PageIndSetActive, oPageIndSetActive27);
    CC27_HOOK(gH_PageIndVibrant, cPageInd, sel_registerName("_updateVibrantColorMatrix"), "v", @[], H_PageIndVibrant, oPageIndVibrant27);
    CC27_HOOK(gH_PageIndLayout, cPageInd, @selector(layoutSubviews), "v", @[], H_PageIndLayout, oPageIndLayout27);

    CC27_HOOK(gH_AccLayout, cAcc, @selector(layoutSubviews), "v", @[], H_AccLayout, oAccLayout27);
    CC27_HOOK(gH_AccHighlight, cAcc, @selector(setHighlighted:), "v", @[@"B"], H_AccHighlight, oAccHighlight27);

    CC27_HOOK(gH_PromLayout, cProm, @selector(layoutSubviews), "v", @[], H_PromLayout, oPromLayout27);
    CC27_HOOK(gH_PromUpdateStyle, cProm, sel_registerName("_updateStyle"), "v", @[], H_PromUpdateStyle, oPromUpdateStyle27);
    CC27_HOOK(gH_PromSetSel, cProm, @selector(setSelected:), "v", @[@"B"], H_PromSetSel, oPromSetSel27);

    CC27_HOOK(gH_TileHighlight, cTile, @selector(setHighlighted:), "v", @[@"B"], H_TileHighlight, oTileHighlight27);
    CC27_HOOK(gH_TileLayout, cTile, @selector(layoutSubviews), "v", @[], H_TileLayout, oTileLayout27);

    CC27_HOOK(gH_RoundHighlight, cRound, @selector(setHighlighted:), "v", @[@"B"], H_RoundHighlight, oRoundHighlight27);
    CC27_HOOK(gH_RoundState, cRound, sel_registerName("updateForStateChangeAnimated:"), "v", @[@"B"], H_RoundState, oRoundState27);
    CC27_HOOK(gH_RoundLayout, cRound, @selector(layoutSubviews), "v", @[], H_RoundLayout, oRoundLayout27);

    CC27_HOOK(gH_FocusBtnHighlight, cFocusBtn, @selector(setHighlighted:), "v", @[@"B"], H_FocusBtnHighlight, oFocusBtnHighlight27);
    CC27_HOOK(gH_FocusBtnOn, cFocusBtn, sel_registerName("setOn:animated:"), "v", (@[@"B", @"B"]), H_FocusBtnOn, oFocusBtnOn27);
    CC27_HOOK(gH_FocusBtnLayout, cFocusBtn, @selector(layoutSubviews), "v", @[], H_FocusBtnLayout, oFocusBtnLayout27);

    CC27_HOOK(gH_FocusTileLayout, cFocusTile, @selector(layoutSubviews), "v", @[], H_FocusTileLayout, oFocusTileLayout27);
    CC27_HOOK(gH_FocusViewLayout, cFocusView, @selector(layoutSubviews), "v", @[], H_FocusViewLayout, oFocusViewLayout27);

    CC27_HOOK(gH_BtnModUpdateApp, cBtnMod, sel_registerName("_updateAppearance"), "v", @[], H_BtnModUpdateApp, oBtnModUpdateApp27);
    CC27_HOOK(gH_BtnModLayout, cBtnMod, @selector(layoutSubviews), "v", @[], H_BtnModLayout, oBtnModLayout27);

    CC27_HOOK(gH_EditBorderPulse, cEditBorder, sel_registerName("_addPulse"), "v", @[], H_EditBorderPulse, oEditBorderPulse27);
    CC27_HOOK(gH_EditBorderUpdate, cEditBorder, sel_registerName("updateModuleBounds:cornerRadius:"), "v", (@[@"{CGRect={CGPoint=dd}{CGSize=dd}}", @"d"]), H_EditBorderUpdate, oEditBorderUpdate27);

    CC27_HOOK(gH_ResizeInit, cResize, sel_registerName("initWithIconCornerRadius:"), "@", @[@"d"], H_ResizeInit, oResizeInit27);
    CC27_HOOK(gH_ResizeRadius, cResize, sel_registerName("setIconCornerRadius:"), "v", @[@"d"], H_ResizeRadius, oResizeRadius27);
    CC27_HOOK(gH_ResizeHighlight, cResize, @selector(setHighlighted:), "v", @[@"B"], H_ResizeHighlight, oResizeHighlight27);

    CC27_HOOK(gH_EmptyCellInit, cEmptyCell, @selector(initWithFrame:), "@", @[@"{CGRect={CGPoint=dd}{CGSize=dd}}"], H_EmptyCellInit, oEmptyCellInit27);
    CC27_HOOK(gH_EmptyCellLayout, cEmptyCell, @selector(layoutSubviews), "v", @[], H_EmptyCellLayout, oEmptyCellLayout27);

    CC27_HOOK(gH_GalleryLayout, cGallery, @selector(viewDidLayoutSubviews), "v", @[], H_GalleryLayout, oGalleryLayout27);
    CC27_HOOK(gH_GalleryTileLayout, cGalleryTile, @selector(layoutSubviews), "v", @[], H_GalleryTileLayout, oGalleryTileLayout27);
    CC27_HOOK(gH_GalleryTileHighlight, cGalleryTile, sel_registerName("_setHighlighted:"), "v", @[@"B"], H_GalleryTileHighlight, oGalleryTileHighlight27);

    CC27_HOOK(gH_AVHeaderLayout, cAVHeader, @selector(layoutSubviews), "v", @[], H_AVHeaderLayout, oAVHeaderLayout27);

    CC27_HOOK(gH_MediaRouteLayout, cMediaRoute, @selector(layoutSubviews), "v", @[], H_MediaRouteLayout, oMediaRouteLayout27);
    CC27_HOOK(gH_MediaRouteHighlight, cMediaRoute, @selector(setHighlighted:), "v", @[@"B"], H_MediaRouteHighlight, oMediaRouteHighlight27);

    CC27_HOOK(gH_NowPlayingLayout, cNowPlaying, @selector(layoutSubviews), "v", @[], H_NowPlayingLayout, oNowPlayingLayout27);

    CC27_HOOK(gH_SliderSetVal, cSlider, sel_registerName("setValue:"), "v", @[@"f"], H_SliderSetVal, oSliderSetVal27);
    CC27_HOOK(gH_SliderLayout, cSlider, @selector(layoutSubviews), "v", @[], H_SliderLayout, oSliderLayout27);

    CC27_HOOK(gH_BrightLayout, cBright, @selector(layoutSubviews), "v", @[], H_BrightLayout, oBrightLayout27);
    CC27_HOOK(gH_VolLayout, cVol, @selector(layoutSubviews), "v", @[], H_VolLayout, oVolLayout27);

    if (cShell && cPageCtrl && cTile && cSlider) {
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
