#import "C27IOS27Experience.h"
#import "C27HookRuntime.h"
#import "C27Five.h"
#import "C27GlassHost.h"
#import "C27Symbols27.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>
#import <stddef.h>
#import <stdint.h>
#import <string.h>

extern void MSHookMessageEx(Class, SEL, IMP, IMP *);

// Pure lightweight visual styling constants.
// ALL custom scroll/stretch/spring/elasticity hooks are permanently removed so
// Control Center runs at native 120Hz with zero backdrop reallocation or heat.
static const CGFloat kCC27EditPulseWidth = 3.0;
static const CGFloat kCC27EditPulseDuration = 0.70;
static const CGFloat kCC27EditPulseMinAlpha = 0.08;

static char kCC27GrayPillKey;
static char kCC27PillStateKey;
static char kCC27HeaderGrayKey;
static char kCC27HeaderStateKey;
static char kCC27ResizeRimKey;
static char kCC27ResizeStateKey;
static char kCC27HearingWidthKey;
static char kCC27FastExpandKey;

static BOOL gExpHooksFullyInstalled = NO;
static BOOL gExpRetryScheduled = NO;
static int gExpRetryCount = 0;
static BOOL gHearingLayoutBusy = NO;

// Cached classes (resolved once at install; zero objc_getClass in hot paths)
static Class gClsShell;
static Class gClsPageCtrl;
static Class gClsPageInd;
static Class gClsCCUIButton;
static Class gClsProm;
static Class gClsEditBorder;
static Class gClsResize;
static Class gClsBtnMod;
static Class gClsHACCShortcut;
static Class gClsHACCStack;
static Class gClsMTMaterial;
static Class gClsGlassView;
static Class gClsGalleryTile;
static Class gClsVolView;
static Class gClsModView;

// Cached Ivar handles (O(1) object_getIvar)
static Ivar gIvShellPlus;
static Ivar gIvShellPower;
static Ivar gIvShellScroll;
static Ivar gIvShellExpanded;
static Ivar gIvPageCtrlIndicators;
static Ivar gIvPageIndImageView;
static Ivar gIvEditBorderInner;
static Ivar gIvResizeMaterial;
static Ivar gIvResizeWhiteTint;
static Ivar gIvResizeContent;
static Ivar gIvResizeShape;
static Ivar gIvBtnModVC;
static Ivar gIvVolBg;
static Ivar gIvVolVC;
static Ivar gIvVolView;
static Ivar gIvModClickInter;

// Cached selectors
static SEL gSelIsActive;
static SEL gSelImageView;
static SEL gSelIndicatorViews;
static SEL gSelIsScrubbing;
static SEL gSelHighlighted;
static SEL gSelIdentifier;

// Hook installation guards (strict one-time protection)
static BOOL gH_ShellLayout;
static BOOL gH_PageCtrlLayout, gH_PageCtrlSetCur, gH_PageCtrlSetDisp, gH_PageCtrlSetScrub, gH_PageCtrlSetState;
static BOOL gH_PageIndSetActive, gH_PageIndVibrant, gH_PageIndLayout;
static BOOL gH_PromLayout, gH_PromUpdateStyle;
static BOOL gH_EditBorderPulse, gH_EditBorderUpdate;
static BOOL gH_ResizeInit, gH_ResizeRadius, gH_ResizeHighlight;
static BOOL gH_BtnModSetExpanded, gH_BtnModLayout;
static BOOL gH_HACCShortcutLayout, gH_HACCStackLayout, gH_GalleryTileLayout;
static BOOL gH_VolSetExpanded, gH_VolRefresh;
static BOOL gH_ModActivationStyle, gH_ModInstallClick, gH_ModDidMoveWindow;

// Original IMP slots
static IMP oShellLayout27;
static IMP oPageCtrlLayout27, oPageCtrlSetCur27, oPageCtrlSetDisp27, oPageCtrlSetScrub27, oPageCtrlSetState27;
static IMP oPageIndSetActive27, oPageIndVibrant27, oPageIndLayout27;
static IMP oPromLayout27, oPromUpdateStyle27;
static IMP oEditBorderPulse27, oEditBorderUpdate27;
static IMP oResizeInit27, oResizeRadius27, oResizeHighlight27;
static IMP oBtnModSetExpanded27, oBtnModLayout27;
static IMP oHACCShortcutLayout27, oHACCStackLayout27, oGalleryTileLayout27;
static IMP oVolSetExpanded27, oVolRefresh27;
static IMP oModActivationStyle27, oModInstallClick27, oModDidMoveWindow27;

@interface C27ExpHeaderState : NSObject
@property (nonatomic) CGRect lastBounds;
@property (nonatomic) BOOL lastDark;
@property (nonatomic) BOOL initialized;
@end
@implementation C27ExpHeaderState
@end

@interface C27ExpPillState : NSObject
@property (nonatomic, weak) UIView *lastActive;
@property (nonatomic) CGRect lastFrame;
@property (nonatomic) BOOL lastScrubbing;
@property (nonatomic) BOOL lastDark;
@property (nonatomic) BOOL initialized;
@end
@implementation C27ExpPillState
@end

@interface C27ExpResizeState : NSObject
@property (nonatomic) CGRect lastContentFrame;
@property (nonatomic) BOOL lastHighlighted;
@property (nonatomic) BOOL lastDark;
@property (nonatomic) BOOL initialized;
@end
@implementation C27ExpResizeState
@end

// Forward declarations for ALL static helpers (strict C99 rule)
static Ivar C27ExpResolveObjIvar(Class cls, const char *name);
static id C27ExpFastIvar(id obj, Ivar iv);
static void C27ExpInitCachedMetadata(void);
static BOOL C27ExpIsDark(UIView *view);
static void C27ExpStyleTopHeaderButton(UIView *button);
static void C27ExpSyncTopHeaderButtons(id shell);
static void C27ExpStylePageIndicator(UIView *indicator);
static void C27ExpUpdatePageControlPill(UIView *pageControl, BOOL animated);
static void C27ExpStyleEditBorder(UIView *borderView);
static void C27ExpStyleResizeHandle(UIView *handle);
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
static BOOL C27ExpIsHearingButtonModule(id mod);
static UIView *C27ExpFindDescendantOfClass(UIView *root, Class cls, NSUInteger maxDepth);
static BOOL C27ExpApplyHearingCardRadius(UIView *card);
static void C27ExpFixHearingShortcut(UIViewController *vc, UIView *hostView);
static void H_BtnModSetExpanded(id self, SEL cmd, BOOL expanded);
static void H_BtnModLayout(id self, SEL cmd);
static void H_HACCShortcutLayout(id self, SEL cmd);
static void H_HACCStackLayout(id self, SEL cmd);
static void C27ExpHideGallerySliderLabels(UIView *root, BOOL inSlider, NSUInteger depth);
static void H_GalleryTileLayout(id self, SEL cmd);
static BOOL C27ExpReadFloatProperty(id target, SEL sel, float *outVal);
static BOOL C27ExpReadVolumeLevel(id volView, float *outVal);
static void C27ExpSyncVolumeHeader(id volView);
static void H_VolViewSetExpanded(id self, SEL cmd, BOOL expanded);
static void H_VolViewRefresh(id self, SEL cmd);
static void C27ExpCancelControlHighlight(UIView *root, NSUInteger depth);
static BOOL C27ExpShellAllowsFastExpand(id shell);
static void C27ExpAttachFastExpand(UIView *moduleView);
static NSInteger H_ModActivationStyle(id self, SEL cmd, id interaction);
static void H_ModInstallClick(id self, SEL cmd);
static void H_ModDidMoveWindow(id self, SEL cmd);
static void C27ExpInstallAllHooks(void);

static Ivar C27ExpResolveObjIvar(Class cls, const char *name) {
    if (!cls || !name) return NULL;
    Ivar iv = class_getInstanceVariable(cls, name);
    if (!iv) return NULL;
    const char *enc = ivar_getTypeEncoding(iv);
    return (enc && enc[0] == '@') ? iv : NULL;
}

static id C27ExpFastIvar(id obj, Ivar iv) {
    if (!obj || !iv) return nil;
    return object_getIvar(obj, iv);
}

static void C27ExpInitCachedMetadata(void) {
    if (!gSelIsActive) gSelIsActive = sel_registerName("isActive");
    if (!gSelImageView) gSelImageView = @selector(imageView);
    if (!gSelIndicatorViews) gSelIndicatorViews = sel_registerName("indicatorViews");
    if (!gSelIsScrubbing) gSelIsScrubbing = sel_registerName("isScrubbing");
    if (!gSelHighlighted) gSelHighlighted = sel_registerName("highlighted");
    if (!gSelIdentifier) gSelIdentifier = sel_registerName("identifier");

    if (!gClsShell) gClsShell = objc_getClass("C27Shell");
    if (!gClsPageCtrl) gClsPageCtrl = objc_getClass("C27PageControl");
    if (!gClsPageInd) gClsPageInd = objc_getClass("C27PageIndicatorView");
    if (!gClsCCUIButton) gClsCCUIButton = objc_getClass("CCUIButtonModuleView");
    if (!gClsProm) gClsProm = objc_getClass("C27ProminentButton");
    if (!gClsEditBorder) gClsEditBorder = objc_getClass("C27EditBorderView");
    if (!gClsResize) gClsResize = objc_getClass("C27ResizeHandle");
    if (!gClsBtnMod) gClsBtnMod = objc_getClass("C27ButtonModuleView");
    if (!gClsHACCShortcut) gClsHACCShortcut = objc_getClass("HACCShortcutViewController");
    if (!gClsHACCStack) gClsHACCStack = objc_getClass("HACCStackView");
    if (!gClsMTMaterial) gClsMTMaterial = objc_getClass("MTMaterialView");
    if (!gClsGlassView) gClsGlassView = objc_getClass("C27GlassView");
    if (!gClsGalleryTile) gClsGalleryTile = objc_getClass("C27GalleryTileView");
    if (!gClsVolView) gClsVolView = objc_getClass("C27VolumeView");
    if (!gClsModView) gClsModView = objc_getClass("C27ModuleView");

    if (gClsShell && !gIvShellPlus) {
        gIvShellPlus = C27ExpResolveObjIvar(gClsShell, "_plus");
        gIvShellPower = C27ExpResolveObjIvar(gClsShell, "_power");
        gIvShellScroll = C27ExpResolveObjIvar(gClsShell, "_scroll");
        gIvShellExpanded = C27ExpResolveObjIvar(gClsShell, "_expandedModule");
    }
    if (gClsModView && !gIvModClickInter) {
        gIvModClickInter = C27ExpResolveObjIvar(gClsModView, "_clickInteraction");
    }
    if (gClsBtnMod && !gIvBtnModVC) {
        gIvBtnModVC = C27ExpResolveObjIvar(gClsBtnMod, "_vc");
    }
    if (gClsVolView && !gIvVolBg) {
        gIvVolBg = C27ExpResolveObjIvar(gClsVolView, "_background");
        gIvVolVC = C27ExpResolveObjIvar(gClsVolView, "_vc");
        gIvVolView = C27ExpResolveObjIvar(gClsVolView, "_volumeView");
    }
    if (gClsPageCtrl && !gIvPageCtrlIndicators) {
        gIvPageCtrlIndicators = C27ExpResolveObjIvar(gClsPageCtrl, "_indicators");
    }
    if (gClsPageInd && !gIvPageIndImageView) {
        gIvPageIndImageView = C27ExpResolveObjIvar(gClsPageInd, "_imageView");
    }
    if (gClsEditBorder && !gIvEditBorderInner) {
        gIvEditBorderInner = C27ExpResolveObjIvar(gClsEditBorder, "_border");
    }
    if (gClsResize && !gIvResizeMaterial) {
        gIvResizeMaterial = C27ExpResolveObjIvar(gClsResize, "_material");
        gIvResizeWhiteTint = C27ExpResolveObjIvar(gClsResize, "_whiteTint");
        gIvResizeContent = C27ExpResolveObjIvar(gClsResize, "_content");
        gIvResizeShape = C27ExpResolveObjIvar(gClsResize, "_shape");
    }
}

static BOOL C27ExpIsDark(UIView *view) {
    UIUserInterfaceStyle style = view ? view.traitCollection.userInterfaceStyle : UIUserInterfaceStyleUnspecified;
    if (style == UIUserInterfaceStyleUnspecified) {
        style = UIScreen.mainScreen.traitCollection.userInterfaceStyle;
    }
    return style == UIUserInterfaceStyleDark;
}

#pragma mark - Top Header '+' & Power Neutral Gray Discs (Zero Blur, Zero White Ring)

static void C27ExpStyleTopHeaderButton(UIView *button) {
    if (!NSThread.isMainThread || ![button isKindOfClass:UIView.class]) return;
    CGRect b = button.bounds;
    if (b.size.width < 12.0 || b.size.height < 12.0 || b.size.width > 64.0 || b.size.height > 64.0) return;

    BOOL dark = C27ExpIsDark(button);
    C27ExpHeaderState *hs = objc_getAssociatedObject(button, &kCC27HeaderStateKey);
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
        hs = [C27ExpHeaderState new];
        objc_setAssociatedObject(button, &kCC27HeaderStateKey, hs, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    hs.lastBounds = b;
    hs.lastDark = dark;
    hs.initialized = YES;
}

static void C27ExpSyncTopHeaderButtons(id shell) {
    if (!shell) return;
    UIView *plusBtn = C27ExpFastIvar(shell, gIvShellPlus);
    UIView *powerBtn = C27ExpFastIvar(shell, gIvShellPower);
    if ([plusBtn isKindOfClass:UIView.class]) {
        C27ExpStyleTopHeaderButton(plusBtn);
    }
    if ([powerBtn isKindOfClass:UIView.class]) {
        C27ExpStyleTopHeaderButton(powerBtn);
    }
}

#pragma mark - Side Page Control (Neutral Gray Active Pill, Zero White Ring, Zero Spring)

static void C27ExpStylePageIndicator(UIView *indicator) {
    if (!NSThread.isMainThread || ![indicator isKindOfClass:UIView.class]) return;
    BOOL active = C27FiveBool(indicator, gSelIsActive);
    UIImageView *iv = C27FiveObject(indicator, gSelImageView);
    if (![iv isKindOfClass:UIImageView.class]) {
        iv = C27ExpFastIvar(indicator, gIvPageIndImageView);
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

static void C27ExpUpdatePageControlPill(UIView *pageControl, BOOL animated) {
    if (!NSThread.isMainThread || ![pageControl isKindOfClass:UIView.class]) return;
    NSArray *indicators = C27FiveObject(pageControl, gSelIndicatorViews);
    if (![indicators isKindOfClass:NSArray.class]) {
        indicators = C27ExpFastIvar(pageControl, gIvPageCtrlIndicators);
    }
    if (![indicators isKindOfClass:NSArray.class] || !indicators.count) return;

    UIView *activeInd = nil;
    for (UIView *ind in indicators) {
        if (![ind isKindOfClass:UIView.class]) continue;
        C27ExpStylePageIndicator(ind);
        if (!activeInd && C27FiveBool(ind, gSelIsActive)) {
            activeInd = ind;
        }
    }

    UIView *pill = objc_getAssociatedObject(pageControl, &kCC27GrayPillKey);
    if (!activeInd || CGRectIsEmpty(activeInd.frame)) {
        if (pill && !pill.hidden) pill.hidden = YES;
        return;
    }

    BOOL scrubbing = C27FiveBool(pageControl, gSelIsScrubbing);
    BOOL dark = C27ExpIsDark(pageControl);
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

    C27ExpPillState *ps = objc_getAssociatedObject(pageControl, &kCC27PillStateKey);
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
        ps = [C27ExpPillState new];
        objc_setAssociatedObject(pageControl, &kCC27PillStateKey, ps, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    ps.lastActive = activeInd;
    ps.lastFrame = pillFrame;
    ps.lastScrubbing = scrubbing;
    ps.lastDark = dark;
    ps.initialized = YES;
}

#pragma mark - Edit Mode Border & Translucent Liquid Glass Resize Handle (Native Position Untouched)

static void C27ExpStyleEditBorder(UIView *borderView) {
    if (!NSThread.isMainThread || ![borderView isKindOfClass:UIView.class]) return;
    UIView *inner = C27ExpFastIvar(borderView, gIvEditBorderInner);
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

static void C27ExpStyleResizeHandle(UIView *handle) {
    if (!NSThread.isMainThread || ![handle isKindOfClass:UIView.class]) return;
    // Never mutate handle.center — keep native position verbatim.
    BOOL dark = C27ExpIsDark(handle);
    BOOL hi = C27FiveBool(handle, gSelHighlighted);
    UIView *content = C27ExpFastIvar(handle, gIvResizeContent);
    CGRect contentFrame = [content isKindOfClass:UIView.class] ? content.frame : handle.bounds;

    C27ExpResizeState *rs = objc_getAssociatedObject(handle, &kCC27ResizeStateKey);
    CAShapeLayer *rim = objc_getAssociatedObject(handle, &kCC27ResizeRimKey);
    if (rs && rs.initialized && rim && rim.superlayer == handle.layer &&
        rs.lastDark == dark && rs.lastHighlighted == hi &&
        CGRectEqualToRect(rs.lastContentFrame, contentFrame)) {
        return;
    }

    UIView *material = C27ExpFastIvar(handle, gIvResizeMaterial);
    if ([material isKindOfClass:UIView.class]) {
        material.alpha = hi ? 0.52 : 0.24;
    }
    UIView *whiteTint = C27ExpFastIvar(handle, gIvResizeWhiteTint);
    if ([whiteTint isKindOfClass:UIView.class]) {
        whiteTint.alpha = hi ? 0.50 : (dark ? 0.18 : 0.24);
    }

    id shapeObj = C27ExpFastIvar(handle, gIvResizeShape);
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
        rs = [C27ExpResizeState new];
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
    C27ExpSyncTopHeaderButtons(self);
}

static void H_PageCtrlLayout(id self, SEL cmd) {
    if (oPageCtrlLayout27) ((void(*)(id, SEL))oPageCtrlLayout27)(self, cmd);
    C27ExpUpdatePageControlPill((UIView *)self, NO);
}

static void H_PageCtrlSetCur(id self, SEL cmd, NSInteger page) {
    if (oPageCtrlSetCur27) ((void(*)(id, SEL, NSInteger))oPageCtrlSetCur27)(self, cmd, page);
    C27ExpUpdatePageControlPill((UIView *)self, YES);
}

static void H_PageCtrlSetDisp(id self, SEL cmd, NSInteger page) {
    if (oPageCtrlSetDisp27) ((void(*)(id, SEL, NSInteger))oPageCtrlSetDisp27)(self, cmd, page);
    C27ExpUpdatePageControlPill((UIView *)self, YES);
}

static void H_PageCtrlSetScrub(id self, SEL cmd, BOOL scrubbing) {
    if (oPageCtrlSetScrub27) ((void(*)(id, SEL, BOOL))oPageCtrlSetScrub27)(self, cmd, scrubbing);
    C27ExpUpdatePageControlPill((UIView *)self, YES);
}

static void H_PageCtrlSetState(id self, SEL cmd, NSInteger state) {
    if (oPageCtrlSetState27) ((void(*)(id, SEL, NSInteger))oPageCtrlSetState27)(self, cmd, state);
    C27ExpUpdatePageControlPill((UIView *)self, YES);
}

static void H_PageIndSetActive(id self, SEL cmd, BOOL active) {
    if (oPageIndSetActive27) ((void(*)(id, SEL, BOOL))oPageIndSetActive27)(self, cmd, active);
    C27ExpStylePageIndicator((UIView *)self);
}

static void H_PageIndVibrant(id self, SEL cmd) {
    if (oPageIndVibrant27) ((void(*)(id, SEL))oPageIndVibrant27)(self, cmd);
    C27ExpStylePageIndicator((UIView *)self);
}

static void H_PageIndLayout(id self, SEL cmd) {
    if (oPageIndLayout27) ((void(*)(id, SEL))oPageIndLayout27)(self, cmd);
    C27ExpStylePageIndicator((UIView *)self);
}

static void H_PromLayout(id self, SEL cmd) {
    if (oPromLayout27) ((void(*)(id, SEL))oPromLayout27)(self, cmd);
    C27ExpStyleTopHeaderButton((UIView *)self);
}

static void H_PromUpdateStyle(id self, SEL cmd) {
    if (oPromUpdateStyle27) ((void(*)(id, SEL))oPromUpdateStyle27)(self, cmd);
    C27ExpStyleTopHeaderButton((UIView *)self);
}

static void H_EditBorderPulse(id self, SEL cmd) {
    if (oEditBorderPulse27) ((void(*)(id, SEL))oEditBorderPulse27)(self, cmd);
    C27ExpStyleEditBorder((UIView *)self);
}

static void H_EditBorderUpdate(id self, SEL cmd, CGRect bounds, CGFloat radius) {
    if (oEditBorderUpdate27) ((void(*)(id, SEL, CGRect, CGFloat))oEditBorderUpdate27)(self, cmd, bounds, radius);
    C27ExpStyleEditBorder((UIView *)self);
}

static id H_ResizeInit(id self, SEL cmd, CGFloat radius) {
    id res = oResizeInit27 ? ((id(*)(id, SEL, CGFloat))oResizeInit27)(self, cmd, radius) : self;
    C27ExpStyleResizeHandle((UIView *)res);
    return res;
}

static void H_ResizeRadius(id self, SEL cmd, CGFloat radius) {
    if (oResizeRadius27) ((void(*)(id, SEL, CGFloat))oResizeRadius27)(self, cmd, radius);
    C27ExpResizeState *rs = objc_getAssociatedObject(self, &kCC27ResizeStateKey);
    if (rs) rs.initialized = NO;
    C27ExpStyleResizeHandle((UIView *)self);
}

static void H_ResizeHighlight(id self, SEL cmd, BOOL highlighted) {
    if (oResizeHighlight27) ((void(*)(id, SEL, BOOL))oResizeHighlight27)(self, cmd, highlighted);
    if (!NSThread.isMainThread) return;
    C27ExpStyleResizeHandle((UIView *)self);
}

#pragma mark - Hearing Expanded Width & Card Corner Repair

static BOOL C27ExpIsHearingButtonModule(id mod) {
    if (!mod) return NO;
    id vc = C27ExpFastIvar(mod, gIvBtnModVC);
    if (vc) {
        if (gClsHACCShortcut && [vc isKindOfClass:gClsHACCShortcut]) return YES;
        const char *vcName = class_getName([vc class]);
        if (vcName && strstr(vcName, "HACC") != NULL) return YES;
    }
    if (gSelIdentifier && [mod respondsToSelector:gSelIdentifier]) {
        id ident = ((id(*)(id, SEL))objc_msgSend)(mod, gSelIdentifier);
        if ([ident isKindOfClass:NSString.class]) {
            NSString *s = (NSString *)ident;
            if ([s rangeOfString:@"hearing" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                return YES;
            }
        }
    }
    return NO;
}

static UIView *C27ExpFindDescendantOfClass(UIView *root, Class cls, NSUInteger maxDepth) {
    if (!root || !cls) return nil;
    if ([root isKindOfClass:cls]) return root;
    if (maxDepth == 0) return nil;
    for (UIView *sub in root.subviews) {
        UIView *found = C27ExpFindDescendantOfClass(sub, cls, maxDepth - 1);
        if (found) return found;
    }
    return nil;
}

static BOOL C27ExpApplyHearingCardRadius(UIView *card) {
    if (!card || card.hidden || card.alpha <= 0.01) return NO;
    CGRect b = card.bounds;
    CGFloat w = b.size.width, h = b.size.height;
    if (!isfinite(w) || !isfinite(h) || w < 40.0 || h < 24.0) return NO;

    CGFloat r = MIN(h * 0.5, 37.0);
    CALayerCornerCurve curve = (r >= h * 0.5 - 0.5) ? kCACornerCurveCircular : kCACornerCurveContinuous;
    BOOL changed = NO;

    BOOL hasGlass = (gClsGlassView != Nil && C27ExpFindDescendantOfClass(card, gClsGlassView, 3) != nil);
    BOOL needClip = !hasGlass;
    if (fabs(card.layer.cornerRadius - r) > 0.25 || (needClip && !card.clipsToBounds) ||
        ![card.layer.cornerCurve isEqualToString:curve]) {
        card.layer.cornerRadius = r;
        card.layer.cornerCurve = curve;
        if (needClip) card.clipsToBounds = YES;
        changed = YES;
    }

    NSArray<UIView *> *level1 = card.subviews;
    for (UIView *sub in level1) {
        if (!sub || (gClsGlassView && [sub isKindOfClass:gClsGlassView])) continue;
        if (gClsMTMaterial && [sub isKindOfClass:gClsMTMaterial] &&
            sub.translatesAutoresizingMaskIntoConstraints &&
            fabs(sub.bounds.size.height - h) <= 4.0 && sub.bounds.size.width < w - 4.0) {
            sub.frame = b;
            changed = YES;
        }
        CGFloat sw = sub.bounds.size.width, sh = sub.bounds.size.height;
        if (isfinite(sw) && isfinite(sh) && sw >= w - 6.0 && sh >= h - 6.0) {
            if (fabs(sub.layer.cornerRadius - r) > 0.25 || (needClip && !sub.clipsToBounds) ||
                ![sub.layer.cornerCurve isEqualToString:curve]) {
                sub.layer.cornerRadius = r;
                sub.layer.cornerCurve = curve;
                if (needClip) sub.clipsToBounds = YES;
                changed = YES;
            }
            for (UIView *sub2 in sub.subviews) {
                if (!sub2 || (gClsGlassView && [sub2 isKindOfClass:gClsGlassView])) continue;
                CGFloat sw2 = sub2.bounds.size.width, sh2 = sub2.bounds.size.height;
                if (isfinite(sw2) && isfinite(sh2) && sw2 >= w - 6.0 && sh2 >= h - 6.0) {
                    if (fabs(sub2.layer.cornerRadius - r) > 0.25 || (needClip && !sub2.clipsToBounds) ||
                        ![sub2.layer.cornerCurve isEqualToString:curve]) {
                        sub2.layer.cornerRadius = r;
                        sub2.layer.cornerCurve = curve;
                        if (needClip) sub2.clipsToBounds = YES;
                        changed = YES;
                    }
                }
            }
        }
    }
    return changed;
}

static void C27ExpFixHearingShortcut(UIViewController *vc, UIView *hostView) {
    if (gHearingLayoutBusy || !NSThread.isMainThread) return;
    if (!gClsHACCShortcut) gClsHACCShortcut = objc_getClass("HACCShortcutViewController");
    if (!gClsHACCStack) gClsHACCStack = objc_getClass("HACCStackView");
    if (!gClsMTMaterial) gClsMTMaterial = objc_getClass("MTMaterialView");
    if (!gClsGlassView) gClsGlassView = objc_getClass("C27GlassView");

    UIView *vcView = (vc && [vc isKindOfClass:UIViewController.class]) ? vc.viewIfLoaded : nil;
    if (!vcView && hostView) {
        id ivVC = C27ExpFastIvar(hostView, gIvBtnModVC);
        if ([ivVC isKindOfClass:UIViewController.class]) {
            vc = (UIViewController *)ivVC;
            vcView = vc.viewIfLoaded;
        }
    }
    if (!vcView) return;

    UIScrollView *scroll = (UIScrollView *)C27ExpFindDescendantOfClass(vcView, UIScrollView.class, 4);
    UIStackView *stack = nil;
    if (scroll && gClsHACCStack) {
        stack = (UIStackView *)C27ExpFindDescendantOfClass(scroll, gClsHACCStack, 4);
    }
    if (!stack && scroll) {
        stack = (UIStackView *)C27ExpFindDescendantOfClass(scroll, UIStackView.class, 4);
    }
    if (!stack) {
        stack = (UIStackView *)C27ExpFindDescendantOfClass(vcView, gClsHACCStack ? gClsHACCStack : UIStackView.class, 5);
    }
    if (![stack isKindOfClass:UIStackView.class]) return;

    CGFloat targetW = 0.0;
    if (hostView && isfinite(hostView.bounds.size.width)) targetW = MAX(targetW, hostView.bounds.size.width);
    if (isfinite(vcView.bounds.size.width)) targetW = MAX(targetW, vcView.bounds.size.width);
    if (vcView.superview && isfinite(vcView.superview.bounds.size.width)) targetW = MAX(targetW, vcView.superview.bounds.size.width);
    if (scroll && isfinite(scroll.bounds.size.width)) targetW = MAX(targetW, scroll.bounds.size.width);
    if (!isfinite(targetW) || targetW <= 120.0) return;

    BOOL changed = NO;
    gHearingLayoutBusy = YES;
    @try {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];

        if (vcView.translatesAutoresizingMaskIntoConstraints &&
            vcView.bounds.size.width < targetW - 1.0 &&
            vcView.superview && vcView.superview.bounds.size.width >= targetW - 1.0) {
            CGRect vf = vcView.frame;
            vf.origin.x = 0.0;
            vf.size.width = targetW;
            vcView.frame = vf;
            changed = YES;
        }
        if (scroll && scroll.translatesAutoresizingMaskIntoConstraints &&
            scroll.bounds.size.width < targetW - 1.0) {
            CGRect scf = scroll.frame;
            scf.origin.x = 0.0;
            scf.size.width = targetW;
            scroll.frame = scf;
            changed = YES;
        }

        if (stack.alignment != UIStackViewAlignmentFill) {
            stack.alignment = UIStackViewAlignmentFill;
            changed = YES;
        }

        NSMutableArray<UIView *> *constraintOwners = [NSMutableArray arrayWithObject:stack];
        if (scroll) [constraintOwners addObject:scroll];
        [constraintOwners addObject:vcView];
        for (UIView *card in stack.arrangedSubviews) {
            if (card) [constraintOwners addObject:card];
        }
        for (UIView *owner in constraintOwners) {
            for (NSLayoutConstraint *c in owner.constraints) {
                if (c.active && c.firstAttribute == NSLayoutAttributeWidth &&
                    c.secondItem == nil && c.relation == NSLayoutRelationEqual &&
                    c.constant > 1.0 && c.constant < targetW - 2.0) {
                    c.constant = targetW;
                    changed = YES;
                }
            }
        }

        if (!stack.translatesAutoresizingMaskIntoConstraints) {
            NSLayoutConstraint *wc = objc_getAssociatedObject(stack, &kCC27HearingWidthKey);
            if (!wc) {
                wc = [stack.widthAnchor constraintEqualToConstant:targetW];
                wc.priority = 999;
                wc.active = YES;
                objc_setAssociatedObject(stack, &kCC27HearingWidthKey, wc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                changed = YES;
            } else {
                if (!wc.active) { wc.active = YES; changed = YES; }
                if (fabs(wc.constant - targetW) > 0.5) { wc.constant = targetW; changed = YES; }
            }
        }

        if (fabs(stack.frame.size.width - targetW) > 1.0) {
            CGSize fitted = [stack systemLayoutSizeFittingSize:CGSizeMake(targetW, 0.0)
                                 withHorizontalFittingPriority:UILayoutPriorityRequired
                                       verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
            CGFloat targetH = MAX(stack.frame.size.height, isfinite(fitted.height) ? fitted.height : 0.0);
            CGRect sf = stack.frame;
            sf.origin.x = 0.0;
            sf.size.width = targetW;
            if (targetH > sf.size.height) sf.size.height = targetH;
            stack.frame = sf;
            if (scroll) {
                CGSize cs = scroll.contentSize;
                if (fabs(cs.width - targetW) > 1.0 || cs.height < targetH) {
                    scroll.contentSize = CGSizeMake(targetW, MAX(cs.height, targetH));
                }
            }
            [stack setNeedsLayout];
            [stack layoutIfNeeded];
            changed = YES;
        }

        for (UIView *card in stack.arrangedSubviews) {
            if (!card || card.hidden || card.alpha <= 0.01) continue;
            if (card.bounds.size.width < targetW - 2.0) {
                [card setNeedsLayout];
                [card layoutIfNeeded];
                if (card.bounds.size.width < targetW - 2.0 && card.translatesAutoresizingMaskIntoConstraints) {
                    CGRect cf = card.frame;
                    cf.origin.x = 0.0;
                    cf.size.width = targetW;
                    card.frame = cf;
                    [card layoutIfNeeded];
                    changed = YES;
                }
            }
            if (C27ExpApplyHearingCardRadius(card)) {
                changed = YES;
            }
            if (gClsGlassView && !C27ExpFindDescendantOfClass(card, gClsGlassView, 5)) {
                changed = YES;
            }
        }

        [CATransaction commit];
    } @finally {
        gHearingLayoutBusy = NO;
    }

    if (changed) {
        C27GlassRefreshModules(C27FiveLiveShell());
    }
}

static void H_BtnModSetExpanded(id self, SEL cmd, BOOL expanded) {
    if (oBtnModSetExpanded27) ((void(*)(id, SEL, BOOL))oBtnModSetExpanded27)(self, cmd, expanded);
    if (!expanded || !NSThread.isMainThread || !C27ExpIsHearingButtonModule(self)) return;
    C27ExpInstallHearingHooksIfNeeded();
    C27ExpFixHearingShortcut(C27ExpFastIvar(self, gIvBtnModVC), (UIView *)self);
    __weak UIView *weakSelf = (UIView *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *strongSelf = weakSelf;
        if (!strongSelf) return;
        C27ExpInstallHearingHooksIfNeeded();
        C27ExpFixHearingShortcut(C27ExpFastIvar(strongSelf, gIvBtnModVC), strongSelf);
    });
}

static void H_BtnModLayout(id self, SEL cmd) {
    if (oBtnModLayout27) ((void(*)(id, SEL))oBtnModLayout27)(self, cmd);
    if (!NSThread.isMainThread) return;
    UIView *v = (UIView *)self;
    if (v.bounds.size.width <= 120.0 || !C27ExpIsHearingButtonModule(self)) return;
    C27ExpInstallHearingHooksIfNeeded();
    C27ExpFixHearingShortcut(C27ExpFastIvar(self, gIvBtnModVC), v);
}

static void H_HACCShortcutLayout(id self, SEL cmd) {
    if (oHACCShortcutLayout27) ((void(*)(id, SEL))oHACCShortcutLayout27)(self, cmd);
    if (!NSThread.isMainThread) return;
    UIViewController *vc = (UIViewController *)self;
    UIView *host = nil;
    for (UIView *p = vc.viewIfLoaded.superview; p; p = p.superview) {
        if (gClsBtnMod && [p isKindOfClass:gClsBtnMod]) { host = p; break; }
    }
    C27ExpFixHearingShortcut(vc, host);
}

static void H_HACCStackLayout(id self, SEL cmd) {
    if (oHACCStackLayout27) ((void(*)(id, SEL))oHACCStackLayout27)(self, cmd);
    if (!NSThread.isMainThread) return;
    UIView *v = (UIView *)self;
    UIViewController *vc = nil;
    UIView *host = nil;
    for (UIView *p = v.superview; p; p = p.superview) {
        if (!vc && gClsHACCShortcut && [p.nextResponder isKindOfClass:gClsHACCShortcut]) {
            vc = (UIViewController *)p.nextResponder;
        }
        if (gClsBtnMod && [p isKindOfClass:gClsBtnMod]) {
            host = p;
            break;
        }
    }
    if (vc || host) {
        C27ExpFixHearingShortcut(vc, host);
    }
}

static void C27ExpHideGallerySliderLabels(UIView *root, BOOL inSlider, NSUInteger depth) {
    if (!root || depth > 8) return;
    if (!inSlider) {
        const char *name = class_getName([root class]);
        if (name && (strstr(name, "SliderView") != NULL ||
                     strcmp(name, "C27VolumeView") == 0 ||
                     strcmp(name, "C27BrightnessView") == 0 ||
                     strcmp(name, "MRUVolumeSlider") == 0)) {
            inSlider = YES;
        }
    }
    if (inSlider && [root isKindOfClass:UILabel.class]) {
        if (!root.hidden || root.alpha > 0.01) {
            root.hidden = YES;
            root.alpha = 0.0;
        }
        return;
    }
    for (UIView *sub in root.subviews) {
        C27ExpHideGallerySliderLabels(sub, inSlider, depth + 1);
    }
}

static void H_GalleryTileLayout(id self, SEL cmd) {
    if (oGalleryTileLayout27) ((void(*)(id, SEL))oGalleryTileLayout27)(self, cmd);
    if (!NSThread.isMainThread) return;
    C27ExpHideGallerySliderLabels((UIView *)self, NO, 0);
}

#pragma mark - Volume Expanded Header State Sync

static BOOL C27ExpReadFloatProperty(id target, SEL sel, float *outVal) {
    if (!target || !sel || !outVal) return NO;
    Class cls = object_getClass(target);
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!m) return NO;
    if (C27HookSignatureMatches(m, "f", @[])) {
        float v = ((float(*)(id, SEL))objc_msgSend)(target, sel);
        if (isfinite(v)) { *outVal = v; return YES; }
    } else if (C27HookSignatureMatches(m, "d", @[])) {
        double v = ((double(*)(id, SEL))objc_msgSend)(target, sel);
        if (isfinite(v)) { *outVal = (float)v; return YES; }
    }
    return NO;
}

static BOOL C27ExpReadVolumeLevel(id volView, float *outVal) {
    if (!volView || !outVal) return NO;
    id vc = C27ExpFastIvar(volView, gIvVolVC);
    if (vc) {
        SEL ctrlSel = sel_registerName("volumeController");
        if (C27HookCanInstall(object_getClass(vc), ctrlSel, "@", @[])) {
            id ctrl = ((id(*)(id, SEL))objc_msgSend)(vc, ctrlSel);
            if (C27ExpReadFloatProperty(ctrl, sel_registerName("volumeValue"), outVal)) return YES;
        }
    }
    id mrView = C27ExpFastIvar(volView, gIvVolView);
    if (mrView) {
        SEL primSel = sel_registerName("primarySlider");
        if (C27HookCanInstall(object_getClass(mrView), primSel, "@", @[])) {
            id slider = ((id(*)(id, SEL))objc_msgSend)(mrView, primSel);
            if (C27ExpReadFloatProperty(slider, @selector(value), outVal)) return YES;
        }
    }
    return NO;
}

static void C27ExpSyncVolumeHeader(id volView) {
    if (!volView || !NSThread.isMainThread) return;
    id bg = C27ExpFastIvar(volView, gIvVolBg);
    if (!bg) return;
    float vol = 0.0f;
    if (!C27ExpReadVolumeLevel(volView, &vol)) return;
    if (vol < 0.0f) vol = 0.0f;
    if (vol > 1.0f) vol = 1.0f;
    SEL setSel = sel_registerName("setSystemVolumeValue:");
    Class bgCls = object_getClass(bg);
    Method m = bgCls ? class_getInstanceMethod(bgCls, setSel) : NULL;
    if (!m) return;
    if (C27HookSignatureMatches(m, "v", @[@"f"])) {
        ((void(*)(id, SEL, float))objc_msgSend)(bg, setSel, vol);
    } else if (C27HookSignatureMatches(m, "v", @[@"d"])) {
        ((void(*)(id, SEL, double))objc_msgSend)(bg, setSel, (double)vol);
    }
}

static void H_VolViewSetExpanded(id self, SEL cmd, BOOL expanded) {
    if (oVolSetExpanded27) ((void(*)(id, SEL, BOOL))oVolSetExpanded27)(self, cmd, expanded);
    if (!expanded || !NSThread.isMainThread) return;
    C27ExpSyncVolumeHeader(self);
    __weak id weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        id strongSelf = weakSelf;
        if (strongSelf) C27ExpSyncVolumeHeader(strongSelf);
    });
}

static void H_VolViewRefresh(id self, SEL cmd) {
    if (oVolRefresh27) ((void(*)(id, SEL))oVolRefresh27)(self, cmd);
    if (!NSThread.isMainThread) return;
    C27ExpSyncVolumeHeader(self);
}

#pragma mark - Fast Long-Press Module Expansion

static void C27ExpCancelControlHighlight(UIView *root, NSUInteger depth) {
    if (!root || depth > 6) return;
    if ([root isKindOfClass:UIControl.class]) {
        UIControl *ctrl = (UIControl *)root;
        if (ctrl.highlighted) ctrl.highlighted = NO;
    }
    for (UIView *sub in root.subviews) {
        C27ExpCancelControlHighlight(sub, depth + 1);
    }
}

static BOOL C27ExpShellAllowsFastExpand(id shell) {
    if (!shell) return NO;
    if (C27FiveBool(shell, sel_registerName("isEditing"))) return NO;
    if (C27ExpFastIvar(shell, gIvShellExpanded) != nil) return NO;
    id scrollObj = C27ExpFastIvar(shell, gIvShellScroll);
    if ([scrollObj isKindOfClass:UIScrollView.class]) {
        UIScrollView *sv = (UIScrollView *)scrollObj;
        if (sv.dragging || sv.decelerating) return NO;
        UIGestureRecognizerState panState = sv.panGestureRecognizer.state;
        if (panState == UIGestureRecognizerStateBegan || panState == UIGestureRecognizerStateChanged) return NO;
    }
    return YES;
}

@interface C27FastExpandDelegate : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)handleFastExpand:(UILongPressGestureRecognizer *)gr;
@end

@implementation C27FastExpandDelegate

+ (instancetype)shared {
    static C27FastExpandDelegate *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [self new]; });
    return inst;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gr {
    UIView *mod = gr.view;
    if (!mod || !mod.window || !gClsModView || ![mod isKindOfClass:gClsModView]) return NO;
    if (C27FiveBool(mod, sel_registerName("isEditing"))) return NO;
    id shell = C27FiveLiveShell();
    if (!C27ExpShellAllowsFastExpand(shell)) return NO;
    id clickInter = C27ExpFastIvar(mod, gIvModClickInter);
    SEL shouldSel = sel_registerName("clickPresentationInteractionShouldBegin:");
    if (C27HookCanInstall(object_getClass(mod), shouldSel, "B", @[@"@"])) {
        if (!((BOOL(*)(id, SEL, id))objc_msgSend)(mod, shouldSel, clickInter)) return NO;
    } else {
        return NO;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    (void)gr;
    if (!other) return NO;
    if ([other isKindOfClass:UIPanGestureRecognizer.class] || [other.view isKindOfClass:UIScrollView.class]) {
        return other.state == UIGestureRecognizerStatePossible;
    }
    const char *clsName = class_getName([other class]);
    if (clsName && (strstr(clsName, "Click") != NULL || strstr(clsName, "TouchDuration") != NULL)) {
        return YES;
    }
    return NO;
}

- (void)handleFastExpand:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    UIView *mod = gr.view;
    if (!mod || !mod.window || !gClsModView || ![mod isKindOfClass:gClsModView]) return;
    if (C27FiveBool(mod, sel_registerName("isEditing"))) return;
    id shell = C27FiveLiveShell();
    if (!C27ExpShellAllowsFastExpand(shell)) return;
    id clickInter = C27ExpFastIvar(mod, gIvModClickInter);
    SEL shouldSel = sel_registerName("clickPresentationInteractionShouldBegin:");
    if (C27HookCanInstall(object_getClass(mod), shouldSel, "B", @[@"@"])) {
        if (!((BOOL(*)(id, SEL, id))objc_msgSend)(mod, shouldSel, clickInter)) return;
    } else {
        return;
    }
    if (clickInter) {
        SEL cancelSel = sel_registerName("cancelInteraction");
        if (C27HookCanInstall(object_getClass(clickInter), cancelSel, "v", @[])) {
            ((void(*)(id, SEL))objc_msgSend)(clickInter, cancelSel);
        }
    }
    C27ExpCancelControlHighlight(mod, 0);
    SEL expandSel = sel_registerName("_expandFromClickInteraction:");
    if (C27HookCanInstall(object_getClass(mod), expandSel, "v", @[@"@"])) {
        ((void(*)(id, SEL, id))objc_msgSend)(mod, expandSel, clickInter);
    }
}

@end

static void C27ExpAttachFastExpand(UIView *moduleView) {
    if (!NSThread.isMainThread || !moduleView || !gClsModView || ![moduleView isKindOfClass:gClsModView]) return;
    if (objc_getAssociatedObject(moduleView, &kCC27FastExpandKey)) return;
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc]
        initWithTarget:[C27FastExpandDelegate shared]
                action:@selector(handleFastExpand:)];
    lp.minimumPressDuration = 0.22;
    lp.allowableMovement = 8.0;
    lp.cancelsTouchesInView = YES;
    lp.delaysTouchesBegan = NO;
    lp.delegate = [C27FastExpandDelegate shared];
    [moduleView addGestureRecognizer:lp];
    objc_setAssociatedObject(moduleView, &kCC27FastExpandKey, lp, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static NSInteger H_ModActivationStyle(id self, SEL cmd, id interaction) {
    (void)self; (void)cmd; (void)interaction; (void)oModActivationStyle27;
    // Override closed-source heavy long-press (2) with default snappy style (0).
    return 0;
}

static void H_ModInstallClick(id self, SEL cmd) {
    if (oModInstallClick27) ((void(*)(id, SEL))oModInstallClick27)(self, cmd);
    if (!NSThread.isMainThread) return;
    C27ExpAttachFastExpand((UIView *)self);
}

static void H_ModDidMoveWindow(id self, SEL cmd) {
    if (oModDidMoveWindow27) ((void(*)(id, SEL))oModDidMoveWindow27)(self, cmd);
    if (!NSThread.isMainThread) return;
    UIView *v = (UIView *)self;
    if (v.window) C27ExpAttachFastExpand(v);
}

#pragma mark - Installer

#define CC27_HOOK(guard, clsObj, selObj, retEnc, argArr, hookFn, origSlot) \
    do { \
        if (!(guard) && (clsObj) && C27HookCanInstall((clsObj), (selObj), (retEnc), (argArr))) { \
            (guard) = YES; \
            MSHookMessageEx((clsObj), (selObj), (IMP)(hookFn), &(origSlot)); \
        } \
    } while (0)

void C27ExpInstallHearingHooksIfNeeded(void) {
    if (!gClsHACCShortcut) gClsHACCShortcut = objc_getClass("HACCShortcutViewController");
    if (!gClsHACCStack) gClsHACCStack = objc_getClass("HACCStackView");
    if (!gClsMTMaterial) gClsMTMaterial = objc_getClass("MTMaterialView");
    if (!gClsGlassView) gClsGlassView = objc_getClass("C27GlassView");
    CC27_HOOK(gH_HACCShortcutLayout, gClsHACCShortcut, @selector(viewDidLayoutSubviews), "v", @[], H_HACCShortcutLayout, oHACCShortcutLayout27);
    CC27_HOOK(gH_HACCStackLayout, gClsHACCStack, @selector(layoutSubviews), "v", @[], H_HACCStackLayout, oHACCStackLayout27);
}

static void C27ExpInstallAllHooks(void) {
    if (gExpHooksFullyInstalled) return;
    C27ExpInitCachedMetadata();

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
        C27Symbols27InstallButtonGlyphGuard();
    }

    CC27_HOOK(gH_PromLayout, gClsProm, @selector(layoutSubviews), "v", @[], H_PromLayout, oPromLayout27);
    CC27_HOOK(gH_PromUpdateStyle, gClsProm, sel_registerName("_updateStyle"), "v", @[], H_PromUpdateStyle, oPromUpdateStyle27);

    CC27_HOOK(gH_EditBorderPulse, gClsEditBorder, sel_registerName("_addPulse"), "v", @[], H_EditBorderPulse, oEditBorderPulse27);
    CC27_HOOK(gH_EditBorderUpdate, gClsEditBorder, sel_registerName("updateModuleBounds:cornerRadius:"), "v", (@[@"{CGRect={CGPoint=dd}{CGSize=dd}}", @"d"]), H_EditBorderUpdate, oEditBorderUpdate27);

    CC27_HOOK(gH_ResizeInit, gClsResize, sel_registerName("initWithIconCornerRadius:"), "@", @[@"d"], H_ResizeInit, oResizeInit27);
    CC27_HOOK(gH_ResizeRadius, gClsResize, sel_registerName("setIconCornerRadius:"), "v", @[@"d"], H_ResizeRadius, oResizeRadius27);
    CC27_HOOK(gH_ResizeHighlight, gClsResize, @selector(setHighlighted:), "v", @[@"B"], H_ResizeHighlight, oResizeHighlight27);

    CC27_HOOK(gH_BtnModSetExpanded, gClsBtnMod, sel_registerName("setExpanded:"), "v", @[@"B"], H_BtnModSetExpanded, oBtnModSetExpanded27);
    CC27_HOOK(gH_BtnModLayout, gClsBtnMod, @selector(layoutSubviews), "v", @[], H_BtnModLayout, oBtnModLayout27);
    CC27_HOOK(gH_GalleryTileLayout, gClsGalleryTile, @selector(layoutSubviews), "v", @[], H_GalleryTileLayout, oGalleryTileLayout27);
    CC27_HOOK(gH_VolSetExpanded, gClsVolView, sel_registerName("setExpanded:"), "v", @[@"B"], H_VolViewSetExpanded, oVolSetExpanded27);
    CC27_HOOK(gH_VolRefresh, gClsVolView, sel_registerName("refresh"), "v", @[], H_VolViewRefresh, oVolRefresh27);

    if (!gH_ModActivationStyle && gClsModView) {
        SEL actSel = sel_registerName("activationStyleForClickPresentationInteraction:");
        if (C27HookCanInstall(gClsModView, actSel, "q", @[@"@"]) ||
            C27HookCanInstall(gClsModView, actSel, "Q", @[@"@"]) ||
            C27HookCanInstall(gClsModView, actSel, "i", @[@"@"])) {
            gH_ModActivationStyle = YES;
            MSHookMessageEx(gClsModView, actSel, (IMP)H_ModActivationStyle, &oModActivationStyle27);
        }
    }
    CC27_HOOK(gH_ModInstallClick, gClsModView, sel_registerName("installClickInteraction"), "v", @[], H_ModInstallClick, oModInstallClick27);
    CC27_HOOK(gH_ModDidMoveWindow, gClsModView, @selector(didMoveToWindow), "v", @[], H_ModDidMoveWindow, oModDidMoveWindow27);

    C27ExpInstallHearingHooksIfNeeded();

    if (gClsShell && gClsPageCtrl && gClsCCUIButton && gClsResize && gClsBtnMod && gClsModView) {
        gExpHooksFullyInstalled = YES;
        return;
    }
    if (!gExpRetryScheduled && gExpRetryCount++ < 120) {
        gExpRetryScheduled = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            gExpRetryScheduled = NO;
            C27ExpInstallAllHooks();
        });
    }
}

void C27IOS27ExperienceInstall(void) {
    if (NSThread.isMainThread) {
        C27ExpInstallAllHooks();
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{ C27ExpInstallAllHooks(); });
    }
}
