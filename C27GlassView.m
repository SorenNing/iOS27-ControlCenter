#import "C27GlassView.h"
#import "C27GlassMath.h"
#import "C27GaussianBackdrop.h"
#import "C27SliderAnimation.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <math.h>

/* Route A: pure GPU live CoreAnimation liquid-glass plate (iOS 13+).
 * - Single shared UIBlurEffectStyleLight (_material) per Z-plane via _setGroupName:.
 * - Zero second per-card CABackdropLayer (eliminates 20+ redundant blur passes/frame).
 * - Zero CPU SDF rasterization, zero background raster queue, zero bitmap cache.
 * - Single offscreen gradient mask (_highlightMask on _highlightGroupLayer) wraps
 *   both the soft inner glow and crisp top/bottom specular highlight borders in one
 *   plusL composite pass; outer dark contour is unmasked (0 extra offscreen pass).
 * - Static and expand/collapse transitions share the exact same live GPU layers
 *   interpolated natively by CoreAnimation at 120Hz -> zero flicker, zero ghost corners. */
static const CGFloat C27BodyInset = 2.0 / 3.0;

static BOOL C27ValidGeometry(CGSize size, CGFloat radius, CGFloat *outRadius) {
    if (!isfinite(size.width) || !isfinite(size.height) ||
        size.width < 2.0 || size.height < 2.0) return NO;
    const CGFloat halfMin = fmin(size.width, size.height) * 0.5;
    CGFloat r = isfinite(radius) ? C27GlassClamp(radius, 0.0, halfMin) : halfMin;
    if (outRadius) *outRadius = r;
    return YES;
}

@interface C27GlassView () {
    UIVisualEffectView *_material;
    CALayer *_neutralTintLayer;
    CALayer *_warmTintLayer;
    CALayer *_outerRimLayer;
    CALayer *_highlightGroupLayer;
    CALayer *_innerGlowLayer;
    CALayer *_topHighlightLayer;
    CAGradientLayer *_highlightMask;
    NSMutableSet<NSString *> *_nativeClockKeys;
    NSHashTable<CALayer *> *_nativeClockSublayers;
    NSString *_glassBackdropGroupName;
    CGRect _layoutBounds;
    CGFloat _layoutRadius;
    BOOL _glassContinuousCorners;
    BOOL _followingTransition;
    BOOL _materialConfigured;
    BOOL _appliedDark;
    BOOL _hasAppliedTheme;
    BOOL _layoutValid;
    BOOL _layoutContinuous;
    BOOL _layoutDark;
}
@property(nonatomic, readwrite) BOOL ready;
- (void)c27Setup;
- (void)c27ApplyBackdropGroupName;
- (void)c27ApplyThemeColors:(BOOL)dark;
- (void)c27LayoutBody:(CGRect)body radius:(CGFloat)radius continuous:(BOOL)continuous dark:(BOOL)dark;
- (void)c27SetReady:(BOOL)ready;
- (void)c27Revoke;
- (void)c27RefreshGeometry;
@end

@implementation C27GlassView

+ (void)trimMemoryCaches {
    // Route A retains zero CPU raster bitmaps.
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) [self c27Setup];
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super initWithCoder:coder])) [self c27Setup];
    return self;
}

- (void)c27Setup {
    _glassCornerRadius = CGFLOAT_MAX;
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.userInteractionEnabled = NO;
    self.clipsToBounds = NO;

    NSDictionary *actions = @{
        @"bounds": NSNull.null,
        @"position": NSNull.null,
        @"hidden": NSNull.null,
        @"cornerRadius": NSNull.null,
        @"cornerCurve": NSNull.null,
        @"borderColor": NSNull.null,
        @"backgroundColor": NSNull.null,
        @"opacity": NSNull.null
    };

    UIBlurEffect *effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleLight];
    _material = [[UIVisualEffectView alloc] initWithEffect:effect];
    _material.userInteractionEnabled = NO;
    _material.clipsToBounds = YES;
    _material.layer.cornerCurve = kCACornerCurveCircular;
    _material.layer.actions = actions;
    _material.hidden = YES;
    [self addSubview:_material];

    _neutralTintLayer = [CALayer layer];
    _neutralTintLayer.actions = actions;
    _neutralTintLayer.masksToBounds = YES;
    _neutralTintLayer.hidden = YES;
    [self.layer addSublayer:_neutralTintLayer];

    _warmTintLayer = [CALayer layer];
    _warmTintLayer.actions = actions;
    _warmTintLayer.backgroundColor = [UIColor colorWithRed:0.46 green:0.44 blue:0.41 alpha:0.09].CGColor;
    _warmTintLayer.masksToBounds = YES;
    _warmTintLayer.hidden = YES;
    [self.layer addSublayer:_warmTintLayer];

    // Unmasked subtle dark outer contour (0 extra offscreen mask pass); top/bottom
    // plusL highlight sits above it so side edges remain subtly dark and grounded.
    _outerRimLayer = [CALayer layer];
    _outerRimLayer.actions = actions;
    _outerRimLayer.backgroundColor = NULL;
    _outerRimLayer.borderWidth = 0.67;
    _outerRimLayer.hidden = YES;
    [self.layer addSublayer:_outerRimLayer];

    // Single masked plusL highlight group combining soft inner glow + crisp specular
    // top/bottom rim in ONE offscreen mask pass (zero white side-edge borders).
    _highlightGroupLayer = [CALayer layer];
    _highlightGroupLayer.actions = actions;
    _highlightGroupLayer.backgroundColor = NULL;
    _highlightGroupLayer.compositingFilter = @"plusL";
    _highlightGroupLayer.hidden = YES;

    _innerGlowLayer = [CALayer layer];
    _innerGlowLayer.actions = actions;
    _innerGlowLayer.backgroundColor = NULL;
    _innerGlowLayer.borderWidth = 2.4;
    [_highlightGroupLayer addSublayer:_innerGlowLayer];

    _topHighlightLayer = [CALayer layer];
    _topHighlightLayer.actions = actions;
    _topHighlightLayer.backgroundColor = NULL;
    _topHighlightLayer.borderWidth = 1.1;
    [_highlightGroupLayer addSublayer:_topHighlightLayer];

    _highlightMask = [CAGradientLayer layer];
    _highlightMask.actions = actions;
    _highlightMask.startPoint = CGPointMake(0.5, 0.0);
    _highlightMask.endPoint = CGPointMake(0.5, 1.0);
    _highlightMask.locations = @[@0.0, @0.18, @0.82, @1.0];
    _highlightMask.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:1.0].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.85].CGColor
    ];
    _highlightGroupLayer.mask = _highlightMask;
    [self.layer addSublayer:_highlightGroupLayer];
}

/* Remains noninteractive even if an owner accidentally enables interaction. */
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)point; (void)event;
    return NO;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    (void)point; (void)event;
    return nil;
}

- (void)setGlassCornerRadius:(CGFloat)radius {
    radius = isfinite(radius) ? MAX(radius, 0.0) : CGFLOAT_MAX;
    if (_glassCornerRadius == radius) return;
    _glassCornerRadius = radius;
    [self c27RefreshGeometry];
    [self setNeedsLayout];
}

- (BOOL)glassContinuousCorners { return _glassContinuousCorners; }
- (void)setGlassContinuousCorners:(BOOL)continuous {
    if (_glassContinuousCorners == continuous) return;
    _glassContinuousCorners = continuous;
    [self c27RefreshGeometry];
    [self setNeedsLayout];
}

- (NSString *)glassBackdropGroupName { return _glassBackdropGroupName; }
- (void)setGlassBackdropGroupName:(NSString *)groupName {
    if (_glassBackdropGroupName == groupName ||
        [_glassBackdropGroupName isEqualToString:groupName]) return;
    _glassBackdropGroupName = [groupName copy];
    [self c27ApplyBackdropGroupName];
}

- (void)c27ApplyBackdropGroupName {
    if (!_material) return;
    static BOOL checked, supported;
    static SEL setGroupSel;
    if (!checked) {
        checked = YES;
        setGroupSel = sel_registerName("_setGroupName:");
        Method m = class_getInstanceMethod(object_getClass(_material), setGroupSel);
        if (m && method_getNumberOfArguments(m) == 3) {
            char ret[16] = {0}, arg[16] = {0};
            method_getReturnType(m, ret, sizeof(ret));
            method_getArgumentType(m, 2, arg, sizeof(arg));
            supported = (ret[0] == 'v' && arg[0] == '@');
        }
    }
    if (supported) {
        ((void(*)(id, SEL, id))objc_msgSend)(_material, setGroupSel, _glassBackdropGroupName);
    }
}

- (void)c27ApplyThemeColors:(BOOL)dark {
    if (_hasAppliedTheme && _appliedDark == dark) return;
    _hasAppliedTheme = YES;
    _appliedDark = dark;
    _neutralTintLayer.backgroundColor = dark
        ? [UIColor colorWithWhite:0.32 alpha:0.30].CGColor
        : [UIColor colorWithWhite:0.40 alpha:0.28].CGColor;
    _outerRimLayer.borderColor = dark
        ? [UIColor colorWithWhite:0.0 alpha:0.24].CGColor
        : [UIColor colorWithWhite:0.0 alpha:0.13].CGColor;
    _innerGlowLayer.borderColor = dark
        ? [UIColor colorWithWhite:1.0 alpha:0.18].CGColor
        : [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    _topHighlightLayer.borderColor = dark
        ? [UIColor colorWithWhite:1.0 alpha:0.48].CGColor
        : [UIColor colorWithWhite:1.0 alpha:0.38].CGColor;
}

- (void)c27LayoutBody:(CGRect)body radius:(CGFloat)radius continuous:(BOOL)continuous dark:(BOOL)dark {
    const CGFloat innerRadius = MAX(radius - C27BodyInset, 0.0);
    const CALayerCornerCurve curve = continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
    const CGRect localBody = CGRectMake(0.0, 0.0, body.size.width, body.size.height);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self c27ApplyThemeColors:dark];

    if (!CGRectEqualToRect(_material.frame, body)) _material.frame = body;
    if (fabs(_material.layer.cornerRadius - innerRadius) > 1e-4) _material.layer.cornerRadius = innerRadius;
    if (_material.layer.cornerCurve != curve) _material.layer.cornerCurve = curve;
    if (_material.hidden) _material.hidden = NO;

    CALayer *roundedPlates[3] = {
        _neutralTintLayer,
        _warmTintLayer,
        _outerRimLayer
    };
    for (NSUInteger i = 0; i < 3; i++) {
        CALayer *layer = roundedPlates[i];
        if (!CGRectEqualToRect(layer.frame, body)) layer.frame = body;
        if (fabs(layer.cornerRadius - innerRadius) > 1e-4) layer.cornerRadius = innerRadius;
        if (layer.cornerCurve != curve) layer.cornerCurve = curve;
        if (layer.hidden) layer.hidden = NO;
    }

    if (!CGRectEqualToRect(_highlightGroupLayer.frame, body)) _highlightGroupLayer.frame = body;
    if (_highlightGroupLayer.hidden) _highlightGroupLayer.hidden = NO;

    CALayer *rims[2] = {_innerGlowLayer, _topHighlightLayer};
    for (NSUInteger i = 0; i < 2; i++) {
        CALayer *rim = rims[i];
        if (!CGRectEqualToRect(rim.frame, localBody)) rim.frame = localBody;
        if (fabs(rim.cornerRadius - innerRadius) > 1e-4) rim.cornerRadius = innerRadius;
        if (rim.cornerCurve != curve) rim.cornerCurve = curve;
    }
    if (_highlightMask && !CGRectEqualToRect(_highlightMask.frame, localBody)) {
        _highlightMask.frame = localBody;
    }

    if (!_materialConfigured && self.window) {
        _materialConfigured = C27ConfigureMaterialBackdrop(_material.layer, 3);
    }
    BOOL visible = !self.hidden && self.window != nil && self.alpha > 0.01;
    C27SetBackdropLayersEnabled(_material.layer, visible, 3);
    [CATransaction commit];
}

- (void)setHidden:(BOOL)hidden {
    const BOOL old = self.hidden;
    [super setHidden:hidden];
    if (old != hidden) {
        BOOL visible = !hidden && self.alpha > 0.01 && self.window != nil;
        C27SetBackdropLayersEnabled(_material.layer, visible && !_material.hidden, 3);
    }
}

- (void)setAlpha:(CGFloat)alpha {
    const BOOL wasVisible = !self.hidden && self.alpha > 0.01;
    [super setAlpha:alpha];
    const BOOL nowVisible = !self.hidden && self.alpha > 0.01;
    if (wasVisible != nowVisible) {
        BOOL visible = nowVisible && self.window != nil;
        C27SetBackdropLayersEnabled(_material.layer, visible && !_material.hidden, 3);
    }
}

- (void)followTransitionBounds:(CGRect)bounds radius:(CGFloat)radius {
    CGFloat clampedRadius = 0.0;
    if (!self.window || !C27ValidGeometry(bounds.size, radius, &clampedRadius)) return;
    _followingTransition = YES;
    _layoutValid = NO;
    _glassCornerRadius = clampedRadius;
    if (!CGRectEqualToRect(self.bounds, bounds)) [super setBounds:bounds];
    const BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    const BOOL continuous = _glassContinuousCorners &&
        C27GlassShouldUseContinuous(bounds.size.width, bounds.size.height, clampedRadius);
    const CGRect body = CGRectMake(bounds.origin.x + C27BodyInset,
                                   bounds.origin.y + C27BodyInset,
                                   bounds.size.width - 2.0 * C27BodyInset,
                                   bounds.size.height - 2.0 * C27BodyInset);
    [self c27LayoutBody:body radius:clampedRadius continuous:continuous dark:dark];
    [self c27SetReady:YES];
}

- (void)endTransitionGeometry {
    if (!_followingTransition) return;
    _followingTransition = NO;
    _layoutValid = NO;
    [self c27RefreshGeometry];
    [self setNeedsLayout];
}

- (void)setBounds:(CGRect)bounds {
    const CGRect old = self.bounds;
    [super setBounds:bounds];
    if (_material && !CGRectEqualToRect(old, self.bounds)) [self c27RefreshGeometry];
}

- (void)setFrame:(CGRect)frame {
    const CGRect old = self.bounds;
    [super setFrame:frame];
    if (_material && !CGRectEqualToRect(old, self.bounds)) [self c27RefreshGeometry];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self c27RefreshGeometry];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) {
        _layoutValid = NO;
        C27SetBackdropLayersEnabled(_material.layer, NO, 3);
        return;
    }
    _materialConfigured = NO;
    _layoutValid = NO;
    [self c27RefreshGeometry];
    [self setNeedsLayout];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    _layoutValid = NO;
    [self c27RefreshGeometry];
}

- (void)c27SetReady:(BOOL)ready {
    if (_ready == ready) return;
    self.ready = ready;
    if (self.readinessChanged) self.readinessChanged(self);
}

- (void)c27Revoke {
    _layoutValid = NO;
    [self c27SetReady:NO];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _material.hidden = YES;
    C27SetBackdropLayersEnabled(_material.layer, NO, 3);
    _neutralTintLayer.hidden = YES;
    _warmTintLayer.hidden = YES;
    _outerRimLayer.hidden = YES;
    _highlightGroupLayer.hidden = YES;
    [CATransaction commit];
}

- (void)c27RefreshGeometry {
    if (_followingTransition) return;
    if (!self.window) {
        if (!self.ready) [self c27Revoke];
        return;
    }
    const CGRect bounds = self.bounds;
    CGFloat clampedRadius = 0.0;
    if (!C27ValidGeometry(bounds.size, _glassCornerRadius, &clampedRadius)) {
        [self c27Revoke];
        return;
    }
    const BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    const BOOL continuous = _glassContinuousCorners &&
        C27GlassShouldUseContinuous(bounds.size.width, bounds.size.height, clampedRadius);
    if (_layoutValid && _ready && _materialConfigured &&
        CGRectEqualToRect(bounds, _layoutBounds) &&
        fabs(clampedRadius - _layoutRadius) < 1e-4 &&
        continuous == _layoutContinuous && dark == _layoutDark &&
        !_material.hidden && !_highlightGroupLayer.hidden) {
        return;
    }
    const CGRect body = CGRectMake(bounds.origin.x + C27BodyInset,
                                   bounds.origin.y + C27BodyInset,
                                   bounds.size.width - 2.0 * C27BodyInset,
                                   bounds.size.height - 2.0 * C27BodyInset);
    [self c27LayoutBody:body radius:clampedRadius continuous:continuous dark:dark];
    _layoutBounds = bounds;
    _layoutRadius = clampedRadius;
    _layoutContinuous = continuous;
    _layoutDark = dark;
    _layoutValid = YES;
    [self c27SetReady:YES];
}

#include "C27GlassNativeClock.inc"

@end
