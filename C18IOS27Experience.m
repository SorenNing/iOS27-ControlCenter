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

// Pure visual styling constants (all custom elasticity / spring / wave physics removed).
static const CGFloat kCC27EditPulseWidth = 3.0;
static const CGFloat kCC27EditPulseDuration = 0.70;
static const CGFloat kCC27EditPulseMinAlpha = 0.08;

static char kCC27GrayPillKey;
static char kCC27PillStateKey;
static char kCC27HeaderGrayKey;
static char kCC27HeaderStateKey;
static char kCC27ResizeRimKey;
static char kCC27ResizeStateKey;

static BOOL gExpHooksFullyInstalled = NO;
static BOOL gExpRetryScheduled = NO;
static int gExpRetryCount = 0;

// Cached classes (resolved once at install; zero objc_getClass in hot paths)
static Class gClsShell;
static Class gClsPageCtrl;
static Class gClsPageInd;
static Class gClsCCUIButton;
static Class gClsProm;
static Class gClsEditBorder;
static Class gClsResize;

// Cached Ivar handles (resolved once at install; O(1) object_getIvar)
static Ivar gIvShellPlus;
static Ivar gIvShellPower;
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

// Hook installation guards (strict one-time protection)
static BOOL gH_ShellLayout;
static BOOL gH_PageCtrlLayout, gH_PageCtrlSetCur, gH_PageCtrlSetDisp, gH_PageCtrlSetScrub, gH_PageCtrlSetState;
static BOOL gH_PageIndSetActive, gH_PageIndVibrant, gH_PageIndLayout;
static BOOL gH_PromLayout, gH_PromUpdateStyle;
static BOOL gH_EditBorderPulse, gH_EditBorderUpdate;
static BOOL gH_ResizeInit, gH_ResizeRadius, gH_ResizeHighlight;

// Original IMP slots
static IMP oShellLayout27;
static IMP oPageCtrlLayout27, oPageCtrlSetCur27, oPageCtrlSetDisp27, oPageCtrlSetScrub27, oPageCtrlSetState27;
static IMP oPageIndSetActive27, oPageIndVibrant27, oPageIndLayout27;
static IMP oPromLayout27, oPromUpdateStyle27;
static IMP oEditBorderPulse27, oEditBorderUpdate27;
static IMP oResizeInit27, oResizeRadius27, oResizeHighlight27;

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

// Forward declarations for ALL static helpers (strict C99 rule)
static Ivar C18ExpResolveObjIvar(Class cls, const char *name);
static id C18ExpFastIvar(id obj, Ivar iv);
static void C18ExpInitCachedMetadata(void);
static BOOL C18ExpIsDark(UIView *view);
static void C18ExpStyleTopHeaderButton(UIView *button);
static void C18ExpSyncTopHeaderButtons(id shell);
static void C18ExpStylePageIndicator(UIView *indicator);
static void C18ExpUpdatePageControlPill(UIView *pageControl, BOOL animated);
static void C18ExpStyleEditBorder(UIView *borderView);
static void C18ExpStyleResizeHandle(UIView *handle);
static void H_ShellLayout(id self, SEL cmd);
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

static Ivar C18ExpResolveObjIvar(Class cls, const char *name) {
    if (!cls || !name) return NULL;
    Ivar iv = class_getInstanceVariable(cls, name);
    if (!iv) return NULL;
    const char *enc = ivar_getTypeEncoding(iv);
    return (enc && enc[0] == '@') ? iv : NULL;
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
    if (!gSelHighlighted) gSelHighlighted = @selector(isHighlighted);

    if (!gClsShell) gClsShell = objc_getClass("C18Shell");
    if (!gClsPageCtrl) gClsPageCtrl = objc_getClass("C18PageControl");
    if (!gClsPageInd) gClsPageInd = objc_getClass("C18PageIndicatorView");
    if (!gClsCCUIButton) gClsCCUIButton = objc_getClass("CCUIButtonModuleView");
    if (!gClsProm) gClsProm = objc_getClass("C18ProminentButton");
    if (!gClsEditBorder) gClsEditBorder = objc_getClass("C18EditBorderView");
    if (!gClsResize) gClsResize = objc_getClass("C18ResizeHandle");

    if (gClsShell && !gIvShellPlus) {
        gIvShellPlus = C18ExpResolveObjIvar(gClsShell, "_plus");
        gIvShellPower = C18ExpResolveObjIvar(gClsShell, "_power");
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

#pragma mark - Side Page Control (Neutral Gray Active Pill, Zero White Ring, Zero Spring)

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
        [UIView animateWithDuration:0.18
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            pill.frame = pillFrame;
            pill.layer.cornerRadius = targetRadius;
            pill.backgroundColor = fillCol;
        } completion:nil];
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

#pragma mark - Hook Trampolines (Pure Visual Styling Only)

static void H_ShellLayout(id self, SEL cmd) {
    if (oShellLayout27) ((void(*)(id, SEL))oShellLayout27)(self, cmd);
    C18ExpSyncTopHeaderButtons(self);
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
