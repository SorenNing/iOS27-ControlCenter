#import "CC27GlassSurface.h"
#import "CC27Preferences.h"
#import <objc/runtime.h>
#import <objc/message.h>

static const void *kCC27PausedBackdropAssocKey = &kCC27PausedBackdropAssocKey;
static const void *kCC27HiddenMaterialAssocKey = &kCC27HiddenMaterialAssocKey;

// Forward declarations (every static function declared before first use)
static NSString *CC27StyleName(CC27GlassStyle style);
static NSString *CC27ShapeName(CC27GlassShape shape);
static NSString *CC27FilterNameFor(CC27GlassStyle style, CC27GlassShape shape, BOOL isDark);
static BOOL CC27LayerIsBackdrop(CALayer *layer);
static BOOL CC27ViewIsNativeMaterial(UIView *view);
static void CC27PauseBackdropLayersRecursive(CALayer *layer, BOOL paused, CALayer *excludeRoot, NSUInteger depth);
static void CC27SuppressNativeMaterialViewsRecursive(UIView *view, BOOL suppress, UIView *excludeSubtree, NSUInteger depth);

static NSString *CC27StyleName(CC27GlassStyle style) {
    switch (style) {
        case CC27GlassStyleClear:   return @"clear";
        case CC27GlassStyleSubdued: return @"subdued";
        case CC27GlassStyleGallery: return @"gallery";
        case CC27GlassStyleFrost:
        default:                    return @"frost";
    }
}

static NSString *CC27ShapeName(CC27GlassShape shape) {
    return (shape == CC27GlassShapeSquircle) ? @"squircle" : @"capsule";
}

static NSString *CC27FilterNameFor(CC27GlassStyle style, CC27GlassShape shape, BOOL isDark) {
    return [NSString stringWithFormat:@"%s%@.%@.%@",
            CC27_FILTER_PREFIX,
            CC27StyleName(style),
            CC27ShapeName(shape),
            isDark ? @"dark" : @"light"];
}

id CC27CreateCAFilterWithType(NSString *filterType) {
    if (!filterType.length) return nil;
    Class cls = NSClassFromString(@"CAFilter");
    SEL sel = NSSelectorFromString(@"filterWithType:");
    if (!cls || ![cls respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL, id))objc_msgSend)(cls, sel, filterType);
}

static BOOL CC27LayerIsBackdrop(CALayer *layer) {
    if (!layer) return NO;
    static Class sBackdropCls = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sBackdropCls = NSClassFromString(@"CABackdropLayer");
    });
    return sBackdropCls != Nil && [layer isKindOfClass:sBackdropCls];
}

static BOOL CC27ViewIsNativeMaterial(UIView *view) {
    if (!view || [view isKindOfClass:CC27GlassSurfaceView.class]) return NO;
    static Class sMTMatCls = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sMTMatCls = NSClassFromString(@"MTMaterialView");
    });
    if (sMTMatCls && [view isKindOfClass:sMTMatCls]) return YES;
    NSString *clsName = NSStringFromClass(view.class);
    return [clsName containsString:@"MaterialView"] && ![clsName containsString:@"OverlayBackground"];
}

static void CC27PauseBackdropLayersRecursive(CALayer *layer, BOOL paused, CALayer *excludeRoot, NSUInteger depth) {
    if (!layer || layer == excludeRoot || depth > 5) return;
    if (CC27LayerIsBackdrop(layer)) {
        SEL setEnabledSel = NSSelectorFromString(@"setEnabled:");
        SEL isEnabledSel = NSSelectorFromString(@"isEnabled");
        if ([layer respondsToSelector:setEnabledSel] && [layer respondsToSelector:isEnabledSel]) {
            NSNumber *wasPausedByUs = objc_getAssociatedObject(layer, kCC27PausedBackdropAssocKey);
            if (paused) {
                BOOL currentlyEnabled = ((BOOL (*)(id, SEL))objc_msgSend)(layer, isEnabledSel);
                if (currentlyEnabled) {
                    objc_setAssociatedObject(layer, kCC27PausedBackdropAssocKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    ((void (*)(id, SEL, BOOL))objc_msgSend)(layer, setEnabledSel, NO);
                }
            } else if (wasPausedByUs.boolValue) {
                objc_setAssociatedObject(layer, kCC27PausedBackdropAssocKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                ((void (*)(id, SEL, BOOL))objc_msgSend)(layer, setEnabledSel, YES);
            }
        }
    }
    NSArray<CALayer *> *subs = [layer.sublayers copy];
    for (CALayer *sub in subs) {
        CC27PauseBackdropLayersRecursive(sub, paused, excludeRoot, depth + 1);
    }
}

static void CC27SuppressNativeMaterialViewsRecursive(UIView *view, BOOL suppress, UIView *excludeSubtree, NSUInteger depth) {
    if (!view || view == excludeSubtree || depth > 3) return;
    if (CC27ViewIsNativeMaterial(view)) {
        // Only suppress pure background material views (no interactive/label/image foreground children)
        BOOL hasForeground = NO;
        for (UIView *child in view.subviews) {
            if ([child isKindOfClass:UIImageView.class] ||
                [child isKindOfClass:UILabel.class] ||
                [child isKindOfClass:UIControl.class]) {
                hasForeground = YES;
                break;
            }
        }
        if (!hasForeground) {
            NSNumber *savedAlpha = objc_getAssociatedObject(view, kCC27HiddenMaterialAssocKey);
            if (suppress) {
                if (!savedAlpha) {
                    objc_setAssociatedObject(view, kCC27HiddenMaterialAssocKey, @(view.alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                if (view.alpha > 0.001) view.alpha = 0.0;
            } else if (savedAlpha) {
                view.alpha = savedAlpha.doubleValue;
                objc_setAssociatedObject(view, kCC27HiddenMaterialAssocKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            CC27PauseBackdropLayersRecursive(view.layer, suppress, excludeSubtree.layer, 0);
            return;
        }
    }
    for (UIView *sub in [view.subviews copy]) {
        CC27SuppressNativeMaterialViewsRecursive(sub, suppress, excludeSubtree, depth + 1);
    }
}

void CC27SetNativeBackdropPaused(UIView *containerView, BOOL paused, UIView *excludeSubtree) {
    if (!containerView) return;
    CC27SuppressNativeMaterialViewsRecursive(containerView, paused, excludeSubtree, 0);
}

@interface CC27GlassSurfaceView ()
@property (nonatomic, strong, nullable) CALayer *backdropLayer;
@property (nonatomic, strong, nullable) UIVisualEffectView *fallbackBlurView;
@property (nonatomic, strong) CALayer *fallbackRimLayer;
@property (nonatomic, copy, nullable) NSString *appliedFilterName;
@property (nonatomic, assign) float appliedScale;
@property (nonatomic, assign) BOOL usingLiveGlass;
@end

@implementation CC27GlassSurfaceView

- (instancetype)initWithStyle:(CC27GlassStyle)style shape:(CC27GlassShape)shape {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _glassStyle = style;
        _glassShape = shape;
        _customCornerRadius = 28.0;
        _appliedScale = -1.0f;
        self.userInteractionEnabled = NO;
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = NO;
        self.layer.masksToBounds = NO;

        [self cc27_setupLayers];
        [self refreshAppearanceAndPerformance];

        __weak CC27GlassSurfaceView *weakSelf = self;
        CC27AddSettingsObserver(self, ^(__unused CC27SettingsSnapshot snap, __unused BOOL throttled) {
            [weakSelf refreshAppearanceAndPerformance];
        });
    }
    return self;
}

- (void)cc27_setupLayers {
    Class bdCls = NSClassFromString(@"CABackdropLayer");
    if (bdCls) {
        CALayer *bd = [[bdCls alloc] init];
        bd.masksToBounds = YES;
        bd.allowsEdgeAntialiasing = YES;

        // CRITICAL (proven on iOS 17.2.1):
        // 1. NEVER share groupName across differently-sized tiles (causes src/dst mismatch & flicker)
        // 2. marginWidth=0, zoom=0, reducesCaptureBitDepth=NO, ignoresScreenClip=YES keep captures 1:1
        SEL setGroupSel = NSSelectorFromString(@"setGroupName:");
        if ([bd respondsToSelector:setGroupSel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(bd, setGroupSel, nil);
        }
        SEL setInPlaceSel = NSSelectorFromString(@"setAllowsInPlaceFiltering:");
        if ([bd respondsToSelector:setInPlaceSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(bd, setInPlaceSel, NO);
        }
        SEL setMarginSel = NSSelectorFromString(@"setMarginWidth:");
        if ([bd respondsToSelector:setMarginSel]) {
            ((void (*)(id, SEL, double))objc_msgSend)(bd, setMarginSel, 0.0);
        }
        SEL setZoomSel = NSSelectorFromString(@"setZoom:");
        if ([bd respondsToSelector:setZoomSel]) {
            ((void (*)(id, SEL, double))objc_msgSend)(bd, setZoomSel, 0.0);
        }
        SEL setBitDepthSel = NSSelectorFromString(@"setReducesCaptureBitDepth:");
        if ([bd respondsToSelector:setBitDepthSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(bd, setBitDepthSel, NO);
        }
        SEL setClipSel = NSSelectorFromString(@"setIgnoresScreenClip:");
        if ([bd respondsToSelector:setClipSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(bd, setClipSel, YES);
        }
        SEL setAwareSel = NSSelectorFromString(@"setWindowServerAware:");
        if ([bd respondsToSelector:setAwareSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(bd, setAwareSel, YES);
        }

        [self.layer addSublayer:bd];
        _backdropLayer = bd;
    }

    // Fail-closed graceful fallback (shown only when backboardd hasn't loaded CC27Backboard yet)
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
    UIVisualEffectView *vev = [[UIVisualEffectView alloc] initWithEffect:blur];
    vev.userInteractionEnabled = NO;
    vev.clipsToBounds = YES;
    vev.hidden = YES;
    [self addSubview:vev];
    _fallbackBlurView = vev;

    CALayer *rim = [CALayer layer];
    rim.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    rim.borderColor = [UIColor colorWithWhite:1.0 alpha:0.34].CGColor;
    rim.backgroundColor = UIColor.clearColor.CGColor;
    rim.hidden = YES;
    [self.layer addSublayer:rim];
    _fallbackRimLayer = rim;
}

- (BOOL)isUsingLiveBackboardGlass {
    return self.usingLiveGlass;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    if (CGRectIsEmpty(b)) return;

    CGFloat radius = self.customCornerRadius;
    BOOL continuous = (self.glassShape == CC27GlassShapeSquircle);
    if (self.glassShape == CC27GlassShapeCapsule || self.glassShape == CC27GlassShapeCircle) {
        radius = MIN(b.size.width, b.size.height) * 0.5;
        continuous = NO;
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (self.backdropLayer) {
        self.backdropLayer.frame = b;
        self.backdropLayer.cornerRadius = radius;
        self.backdropLayer.cornerCurve = continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
    }
    if (self.fallbackBlurView) {
        self.fallbackBlurView.frame = b;
        self.fallbackBlurView.layer.cornerRadius = radius;
        self.fallbackBlurView.layer.cornerCurve = continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
    }
    if (self.fallbackRimLayer) {
        self.fallbackRimLayer.frame = b;
        self.fallbackRimLayer.cornerRadius = radius;
        self.fallbackRimLayer.cornerCurve = continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
    }
    [CATransaction commit];
}

- (void)applyCornerRadius:(CGFloat)radius continuous:(BOOL)continuous {
    BOOL changed = (fabs(self.customCornerRadius - radius) > 0.25) ||
                   ((self.glassShape == CC27GlassShapeSquircle) != continuous);
    self.customCornerRadius = radius;
    self.glassShape = continuous ? CC27GlassShapeSquircle : CC27GlassShapeCapsule;
    if (changed) {
        [self setNeedsLayout];
        [self refreshAppearanceAndPerformance];
    }
}

- (void)prepareForExpansionOrDrag:(BOOL)active {
    _expandedOrDragging = active;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        [self refreshAppearanceAndPerformance];
    }
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        [self refreshAppearanceAndPerformance];
    }
}

- (void)refreshAppearanceAndPerformance {
    CC27SettingsSnapshot cfg = CC27CurrentSettings();
    BOOL isDark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    CC27BackendStatusCode backend = CC27ReadBackendStatus(nullptr, nullptr);
    BOOL liveReady = cfg.enabled && cfg.glassEnabled && (backend == CC27BackendStatusReady) && (self.backdropLayer != nil);
    self.usingLiveGlass = liveReady;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (liveReady) {
        self.fallbackBlurView.hidden = YES;
        self.fallbackRimLayer.hidden = YES;
        self.backdropLayer.hidden = NO;

        SEL setEnabledSel = NSSelectorFromString(@"setEnabled:");
        if ([self.backdropLayer respondsToSelector:setEnabledSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self.backdropLayer, setEnabledSel, YES);
        }

        float targetScale = CC27EffectiveBackdropScale();
        if (fabsf(targetScale - self.appliedScale) > 0.01f) {
            SEL setScaleSel = NSSelectorFromString(@"setScale:");
            if ([self.backdropLayer respondsToSelector:setScaleSel]) {
                ((void (*)(id, SEL, double))objc_msgSend)(self.backdropLayer, setScaleSel, (double)targetScale);
            }
            self.appliedScale = targetScale;
        }

        CC27GlassStyle activeStyle = (self.glassStyle == CC27GlassStyleGallery || self.glassStyle == CC27GlassStyleSubdued)
            ? self.glassStyle : cfg.glassStyle;
        NSString *filterName = CC27FilterNameFor(activeStyle, self.glassShape, isDark);
        if (![filterName isEqualToString:self.appliedFilterName] || self.backdropLayer.filters.count == 0) {
            id filter = CC27CreateCAFilterWithType(filterName);
            if (filter) {
                self.backdropLayer.filters = @[filter];
                self.appliedFilterName = filterName;
            }
        }
    } else {
        if (self.backdropLayer) {
            self.backdropLayer.hidden = YES;
            self.backdropLayer.filters = nil;
            SEL setEnabledSel = NSSelectorFromString(@"setEnabled:");
            if ([self.backdropLayer respondsToSelector:setEnabledSel]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(self.backdropLayer, setEnabledSel, NO);
            }
        }
        self.appliedFilterName = nil;
        if (cfg.enabled && cfg.glassEnabled) {
            self.fallbackBlurView.hidden = NO;
            self.fallbackRimLayer.hidden = NO;
            self.fallbackRimLayer.borderColor = [UIColor colorWithWhite:1.0 alpha:(isDark ? 0.24 : 0.40)].CGColor;
        } else {
            self.fallbackBlurView.hidden = YES;
            self.fallbackRimLayer.hidden = YES;
        }
    }
    [CATransaction commit];
}

@end
