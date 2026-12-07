#import "CC27BackdropController.h"
#import "CC27GlassSurface.h"
#import "CC27Preferences.h"
#import "../common/CC27Metrics.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>

static const void *kCC27SheerTintLayerKey = &kCC27SheerTintLayerKey;
static const void *kCC27FeatherGradientKey = &kCC27FeatherGradientKey;
static const void *kCC27HookedBackdropClassKey = &kCC27HookedBackdropClassKey;

// Forward declarations
static void (*gOrigOverlayLayoutSubviews)(id, SEL) = nullptr;
static void (*gOrigOverlayDidMoveToWindow)(id, SEL) = nullptr;
static void CC27OverlayLayoutSubviews(id self, SEL _cmd);
static void CC27OverlayDidMoveToWindow(id self, SEL _cmd);
static void CC27ConfigureSheerBackdropLayers(UIView *view);
static void CC27ApplyBackdropScaleAndBlur(CALayer *layer, double scale, double blurRadius, double saturation, double zoom, BOOL enabled);

static void CC27ApplyBackdropScaleAndBlur(CALayer *layer, double scale, double blurRadius,
                                          double saturation, double zoom, BOOL enabled) {
    if (!layer) return;
    static Class sBackdropCls = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sBackdropCls = NSClassFromString(@"CABackdropLayer");
    });

    if (sBackdropCls && [layer isKindOfClass:sBackdropCls]) {
        SEL setScaleSel = NSSelectorFromString(@"setScale:");
        if ([layer respondsToSelector:setScaleSel]) {
            // Exact 27.3 modulesBackgroundSheer backdropScale = 0.25 (75% less bandwidth than 0.50!)
            ((void (*)(id, SEL, double))objc_msgSend)(layer, setScaleSel, enabled ? scale : 0.25);
        }
        if (enabled) {
            NSMutableArray *filters = [NSMutableArray arrayWithCapacity:3];
            id blur = CC27CreateCAFilterWithType(@"gaussianBlur");
            if (blur) {
                [blur setValue:@(blurRadius) forKey:@"inputRadius"];
                [blur setValue:@YES forKey:@"inputNormalizeEdges"];
                [blur setValue:@"medium" forKey:@"inputQuality"];
                [filters addObject:blur];
            }
            id sat = CC27CreateCAFilterWithType(@"colorSaturate");
            if (sat) {
                [sat setValue:@(saturation) forKey:@"inputAmount"];
                [filters addObject:sat];
            }
            if (filters.count > 0) {
                layer.filters = filters;
            }
            SEL setZoomSel = NSSelectorFromString(@"setZoom:");
            if ([layer respondsToSelector:setZoomSel]) {
                ((void (*)(id, SEL, double))objc_msgSend)(layer, setZoomSel, zoom);
            }
        }
        return;
    }

    for (CALayer *sub in [layer.sublayers copy]) {
        CC27ApplyBackdropScaleAndBlur(sub, scale, blurRadius, saturation, zoom, enabled);
    }
}

static void CC27ConfigureSheerBackdropLayers(UIView *view) {
    if (!view || CGRectIsEmpty(view.bounds)) return;
    CC27SettingsSnapshot cfg = CC27CurrentSettings();
    BOOL active = cfg.enabled && cfg.sheerBackdropEnabled;

    // 1. Apply exact 27.3 modulesBackgroundSheer.descendantrecipe parameters
    double effScale = CC27IsThermalOrRecordingThrottled() ? 0.18 : kCC27BgSheerBackdropScale;
    CC27ApplyBackdropScaleAndBlur(view.layer,
                                  effScale,
                                  (double)cfg.backdropBlurRadius,
                                  kCC27BgSheerSaturation,
                                  kCC27BgSheerZoom,
                                  active);

    // 2. Apply subtle 27.3 sheer tint (RGB 0.518/0.545/0.584 @ alpha 0.06)
    CALayer *tintLayer = objc_getAssociatedObject(view, kCC27SheerTintLayerKey);
    if (active) {
        if (!tintLayer) {
            tintLayer = [CALayer layer];
            [view.layer addSublayer:tintLayer];
            objc_setAssociatedObject(view, kCC27SheerTintLayerKey, tintLayer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        BOOL isDark = (view.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        tintLayer.hidden = NO;
        tintLayer.frame = view.bounds;
        tintLayer.backgroundColor = [UIColor colorWithRed:kCC27BgSheerTintR
                                                    green:kCC27BgSheerTintG
                                                     blue:kCC27BgSheerTintB
                                                    alpha:(isDark ? kCC27BgSheerTintAlpha * 1.45 : kCC27BgSheerTintAlpha)].CGColor;
        [CATransaction commit];
    } else if (tintLayer) {
        tintLayer.hidden = YES;
    }

    // 3. Apply top feather-edge gradient matching SpringBoardFoundation/controlCenterFeatherBlur.materialrecipe
    CAGradientLayer *feather = objc_getAssociatedObject(view, kCC27FeatherGradientKey);
    if (active) {
        if (!feather) {
            feather = [CAGradientLayer layer];
            feather.startPoint = CGPointMake(0.5, 0.0);
            feather.endPoint = CGPointMake(0.5, 1.0);
            feather.locations = @[@0.0, @0.12, @1.0];
            [view.layer addSublayer:feather];
            objc_setAssociatedObject(view, kCC27FeatherGradientKey, feather, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        feather.hidden = NO;
        feather.frame = CGRectMake(0, 0, view.bounds.size.width, MIN(120.0, view.bounds.size.height * 0.16));
        feather.colors = @[
            (id)[UIColor colorWithWhite:0.0 alpha:0.14].CGColor,
            (id)[UIColor colorWithWhite:0.0 alpha:0.04].CGColor,
            (id)UIColor.clearColor.CGColor,
        ];
        [CATransaction commit];
    } else if (feather) {
        feather.hidden = YES;
    }
}

void CC27RefreshOverlayBackdropView(UIView *view) {
    CC27ConfigureSheerBackdropLayers(view);
}

static void CC27OverlayLayoutSubviews(id self, SEL _cmd) {
    if (gOrigOverlayLayoutSubviews) gOrigOverlayLayoutSubviews(self, _cmd);
    if ([self isKindOfClass:UIView.class]) {
        CC27ConfigureSheerBackdropLayers((UIView *)self);
    }
}

static void CC27OverlayDidMoveToWindow(id self, SEL _cmd) {
    if (gOrigOverlayDidMoveToWindow) gOrigOverlayDidMoveToWindow(self, _cmd);
    if ([self isKindOfClass:UIView.class] && ((UIView *)self).window) {
        CC27ConfigureSheerBackdropLayers((UIView *)self);
    }
}

void CC27InstallBackdropHooks(void) {
    static BOOL gDoneBackdrop = NO;
    if (gDoneBackdrop) return;
    gDoneBackdrop = YES;

    Class bgCls = NSClassFromString(@"CCUIOverlayBackgroundView");
    if (!bgCls) bgCls = NSClassFromString(@"CCUIControlCenterOverlayBackgroundView");
    if (!bgCls) return;

    // Subclass-safe method installation: class_addMethod first so UIView IMP is never touched
    SEL layoutSel = @selector(layoutSubviews);
    Method lm = class_getInstanceMethod(bgCls, layoutSel);
    if (lm) {
        gOrigOverlayLayoutSubviews = (void (*)(id, SEL))method_getImplementation(lm);
        if (!class_addMethod(bgCls, layoutSel, (IMP)CC27OverlayLayoutSubviews, method_getTypeEncoding(lm))) {
            method_setImplementation(lm, (IMP)CC27OverlayLayoutSubviews);
        }
    }

    SEL winSel = @selector(didMoveToWindow);
    Method wm = class_getInstanceMethod(bgCls, winSel);
    if (wm) {
        gOrigOverlayDidMoveToWindow = (void (*)(id, SEL))method_getImplementation(wm);
        if (!class_addMethod(bgCls, winSel, (IMP)CC27OverlayDidMoveToWindow, method_getTypeEncoding(wm))) {
            method_setImplementation(wm, (IMP)CC27OverlayDidMoveToWindow);
        }
    }
    (void)kCC27HookedBackdropClassKey;
}
