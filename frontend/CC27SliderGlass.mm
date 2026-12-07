#import "CC27SliderGlass.h"
#import "CC27GlassSurface.h"
#import "CC27Preferences.h"
#import "../common/CC27Metrics.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>

static const void *kCC27SliderGlassViewKey = &kCC27SliderGlassViewKey;
static const void *kCC27SliderFillMaskKey  = &kCC27SliderFillMaskKey;
static const void *kCC27SliderOrigBgAlphaKey = &kCC27SliderOrigBgAlphaKey;

// Forward declarations (every static function declared before first use)
static void (*gOrigBaseSliderLayout)(id, SEL) = nullptr;
static void (*gOrigContSliderLayout)(id, SEL) = nullptr;
static void (*gOrigStepSliderLayout)(id, SEL) = nullptr;
static void (*gOrigBaseSliderSetRadius)(id, SEL, double) = nullptr;
static void CC27HookBaseSliderLayout(id self, SEL _cmd);
static void CC27HookContSliderLayout(id self, SEL _cmd);
static void CC27HookStepSliderLayout(id self, SEL _cmd);
static void CC27HookBaseSliderSetRadius(id self, SEL _cmd, double radius);
static void CC27SyncSliderFillCircularMask(UIView *slider, CGRect trackBounds, BOOL enabled);
static UIView *CC27SafeValueView(id obj, NSString *key);
static void CC27ApplySliderGlass(UIView *slider);

static UIView *CC27SafeValueView(id obj, NSString *key) {
    if (!obj || !key.length) return nil;
    @try {
        id v = [obj valueForKey:key];
        return [v isKindOfClass:UIView.class] ? (UIView *)v : nil;
    } @catch (__unused NSException *ex) {
        return nil;
    }
}

static void CC27SyncSliderFillCircularMask(UIView *slider, CGRect trackBounds, BOOL enabled) {
    UIView *clipping = CC27SafeValueView(slider, @"valueIndicatorClippingView");
    if (!clipping) clipping = CC27SafeValueView(slider, @"_valueIndicatorClippingView");
    if (!clipping) return;

    CALayer *maskLayer = objc_getAssociatedObject(clipping, kCC27SliderFillMaskKey);
    if (!enabled) {
        if (maskLayer && clipping.layer.mask == maskLayer) {
            clipping.layer.mask = nil;
        }
        objc_setAssociatedObject(clipping, kCC27SliderFillMaskKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    if (!maskLayer) {
        maskLayer = [CALayer layer];
        maskLayer.backgroundColor = UIColor.blackColor.CGColor;
        maskLayer.cornerCurve = kCACornerCurveCircular;
        objc_setAssociatedObject(clipping, kCC27SliderFillMaskKey, maskLayer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGRect insetTrack = CGRectInset(trackBounds, kCC27SliderFillBodyInsetPt, kCC27SliderFillBodyInsetPt);
    if (insetTrack.size.width <= 1.0 || insetTrack.size.height <= 1.0) return;

    CGRect localTrack = [slider convertRect:insetTrack toView:clipping];
    CGFloat trueRadius = MIN(insetTrack.size.width, insetTrack.size.height) * 0.5;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    maskLayer.frame = localTrack;
    maskLayer.cornerRadius = trueRadius;
    maskLayer.cornerCurve = kCACornerCurveCircular;
    if (clipping.layer.mask != maskLayer) {
        clipping.layer.mask = maskLayer;
    }
    [CATransaction commit];
}

static void CC27ApplySliderGlass(UIView *slider) {
    if (!slider || CGRectIsEmpty(slider.bounds)) return;
    CC27SettingsSnapshot cfg = CC27CurrentSettings();
    BOOL active = cfg.enabled && cfg.glassEnabled;

    CC27GlassSurfaceView *glass = objc_getAssociatedObject(slider, kCC27SliderGlassViewKey);
    UIView *trackRef = CC27SafeValueView(slider, @"backgroundView");
    if (!active) {
        if (glass) {
            if (trackRef) {
                NSNumber *origA = objc_getAssociatedObject(trackRef, kCC27SliderOrigBgAlphaKey);
                if (origA) {
                    trackRef.alpha = origA.doubleValue;
                    objc_setAssociatedObject(trackRef, kCC27SliderOrigBgAlphaKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
            }
            CC27SetNativeBackdropPaused(slider, NO, glass);
            [glass removeFromSuperview];
            objc_setAssociatedObject(slider, kCC27SliderGlassViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        CC27SyncSliderFillCircularMask(slider, slider.bounds, NO);
        return;
    }

    if (!glass) {
        glass = [[CC27GlassSurfaceView alloc] initWithStyle:cfg.glassStyle shape:CC27GlassShapeCapsule];
        [slider insertSubview:glass atIndex:0];
        objc_setAssociatedObject(slider, kCC27SliderGlassViewKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGRect trackRect = (trackRef && !CGRectIsEmpty(trackRef.bounds))
        ? [trackRef convertRect:trackRef.bounds toView:slider]
        : slider.bounds;

    [UIView performWithoutAnimation:^{
        glass.frame = trackRect;
        CGFloat shortSide = MIN(trackRect.size.width, trackRect.size.height);
        BOOL isCompactStrip = (shortSide <= 110.0);
        if (isCompactStrip) {
            [glass applyCornerRadius:shortSide * 0.5 continuous:NO];
        } else {
            [glass applyCornerRadius:MIN(shortSide * 0.28, 38.0) continuous:YES];
        }
        [glass refreshAppearanceAndPerformance];
    }];

    BOOL hideNative = glass.isUsingLiveBackboardGlass;
    if (trackRef) {
        NSNumber *origA = objc_getAssociatedObject(trackRef, kCC27SliderOrigBgAlphaKey);
        if (hideNative) {
            if (!origA) {
                objc_setAssociatedObject(trackRef, kCC27SliderOrigBgAlphaKey, @(trackRef.alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            if (trackRef.alpha > 0.001) trackRef.alpha = 0.0;
        } else if (origA) {
            trackRef.alpha = origA.doubleValue;
            objc_setAssociatedObject(trackRef, kCC27SliderOrigBgAlphaKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    CC27SetNativeBackdropPaused(slider, hideNative, glass);
    CC27SyncSliderFillCircularMask(slider, trackRect, YES);
}

void CC27RefreshSliderView(UIView *sliderView) {
    CC27ApplySliderGlass(sliderView);
}

static void CC27HookBaseSliderLayout(id self, SEL _cmd) {
    if (gOrigBaseSliderLayout) gOrigBaseSliderLayout(self, _cmd);
    if ([self isKindOfClass:UIView.class]) CC27ApplySliderGlass((UIView *)self);
}

static void CC27HookContSliderLayout(id self, SEL _cmd) {
    if (gOrigContSliderLayout) gOrigContSliderLayout(self, _cmd);
    if ([self isKindOfClass:UIView.class]) CC27ApplySliderGlass((UIView *)self);
}

static void CC27HookStepSliderLayout(id self, SEL _cmd) {
    if (gOrigStepSliderLayout) gOrigStepSliderLayout(self, _cmd);
    if ([self isKindOfClass:UIView.class]) CC27ApplySliderGlass((UIView *)self);
}

static void CC27HookBaseSliderSetRadius(id self, SEL _cmd, double radius) {
    if (gOrigBaseSliderSetRadius) gOrigBaseSliderSetRadius(self, _cmd, radius);
    if ([self isKindOfClass:UIView.class]) CC27ApplySliderGlass((UIView *)self);
}

void CC27InstallSliderGlassHooks(void) {
    static BOOL gDoneSliders = NO;
    if (gDoneSliders) return;
    gDoneSliders = YES;

    Class baseCls = NSClassFromString(@"CCUIBaseSliderView");
    if (baseCls) {
        SEL layoutSel = @selector(layoutSubviews);
        Method m = class_getInstanceMethod(baseCls, layoutSel);
        if (m) {
            gOrigBaseSliderLayout = (void (*)(id, SEL))method_getImplementation(m);
            if (!class_addMethod(baseCls, layoutSel, (IMP)CC27HookBaseSliderLayout, method_getTypeEncoding(m))) {
                method_setImplementation(m, (IMP)CC27HookBaseSliderLayout);
            }
        }
        SEL radSel = NSSelectorFromString(@"setContinuousSliderCornerRadius:");
        Method rm = class_getInstanceMethod(baseCls, radSel);
        if (rm) {
            gOrigBaseSliderSetRadius = (void (*)(id, SEL, double))method_getImplementation(rm);
            if (!class_addMethod(baseCls, radSel, (IMP)CC27HookBaseSliderSetRadius, method_getTypeEncoding(rm))) {
                method_setImplementation(rm, (IMP)CC27HookBaseSliderSetRadius);
            }
        }
    }

    Class contCls = NSClassFromString(@"CCUIContinuousSliderView");
    if (contCls && contCls != baseCls) {
        SEL layoutSel = @selector(layoutSubviews);
        Method m = class_getInstanceMethod(contCls, layoutSel);
        if (m && method_getImplementation(m) != (IMP)CC27HookBaseSliderLayout) {
            gOrigContSliderLayout = (void (*)(id, SEL))method_getImplementation(m);
            if (!class_addMethod(contCls, layoutSel, (IMP)CC27HookContSliderLayout, method_getTypeEncoding(m))) {
                method_setImplementation(m, (IMP)CC27HookContSliderLayout);
            }
        }
    }

    Class stepCls = NSClassFromString(@"CCUISteppedSliderView");
    if (stepCls && stepCls != baseCls) {
        SEL layoutSel = @selector(layoutSubviews);
        Method m = class_getInstanceMethod(stepCls, layoutSel);
        if (m && method_getImplementation(m) != (IMP)CC27HookBaseSliderLayout) {
            gOrigStepSliderLayout = (void (*)(id, SEL))method_getImplementation(m);
            if (!class_addMethod(stepCls, layoutSel, (IMP)CC27HookStepSliderLayout, method_getTypeEncoding(m))) {
                method_setImplementation(m, (IMP)CC27HookStepSliderLayout);
            }
        }
    }
}
