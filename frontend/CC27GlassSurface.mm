#import "CC27GlassSurface.h"
#import "CC27Preferences.h"
#import <objc/runtime.h>
#import <objc/message.h>

NSString * const kCC27GridSharedBackdropGroupName = @"CC27Grid.L0";

static const void *kCC27PausedBackdropAssocKey = &kCC27PausedBackdropAssocKey;

// Forward declarations
static NSString *CC27StyleName(CC27GlassStyle style);
static NSString *CC27ShapeName(CC27GlassShape shape);
static NSString *CC27FilterNameFor(CC27GlassStyle style, CC27GlassShape shape, BOOL isDark, BOOL refreshBit);
static BOOL CC27LayerIsBackdrop(CALayer *layer);
static void CC27PauseBackdropLayersRecursive(CALayer *layer, BOOL paused, CALayer *excludeRoot, NSUInteger depth);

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

static NSString *CC27FilterNameFor(CC27GlassStyle style, CC27GlassShape shape, BOOL isDark, BOOL refreshBit) {
    return [NSString stringWithFormat:@"%s%@.%@.%@%@",
            CC27_FILTER_PREFIX,
            CC27StyleName(style),
            CC27ShapeName(shape),
            isDark ? @"dark" : @"light",
            refreshBit ? @".r" : @""];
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

static void CC27PauseBackdropLayersRecursive(CALayer *layer, BOOL paused, CALayer *excludeRoot, NSUInteger depth) {
    if (!layer || layer == excludeRoot || depth > 6) return;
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

void CC27SetNativeBackdropPaused(UIView *containerView, BOOL paused, UIView *excludeSubtree) {
    if (!containerView) return;
    CC27PauseBackdropLayersRecursive(containerView.layer, paused, excludeSubtree.layer, 0);
}

@interface CC27GlassSurfaceView ()
@property (nonatomic, strong, nullable) CALayer *backdropLayer;
@property (nonatomic, strong, nullable) UIVisualEffectView *fallbackBlurView;
@property (nonatomic, strong) CALayer *fallbackRimLayer;
@property (nonatomic, copy, nullable) NSString *appliedFilterName;
@property (nonatomic, assign) float appliedScale;
@property (nonatomic, assign) BOOL refreshToggle;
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
        SEL setGroupSel = NSSelectorFromString(@"setAllowsInPlaceFiltering:");
        if ([bd respondsToSelector:setGroupSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(bd, setGroupSel, NO);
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
    self.customCornerRadius = radius;
    self.glassShape = continuous ? CC27GlassShapeSquircle : CC27GlassShapeCapsule;
    [self setNeedsLayout];
    [self refreshAppearanceAndPerformance];
}

- (void)setBackdropGroupName:(NSString *)backdropGroupName {
    if ([_backdropGroupName isEqualToString:backdropGroupName]) return;
    _backdropGroupName = [backdropGroupName copy];
    [self cc27_applyGroupName];
}

- (void)prepareForExpansionOrDrag:(BOOL)active {
    if (_expandedOrDragging == active) return;
    _expandedOrDragging = active;
    [self cc27_applyGroupName];
}

- (void)cc27_applyGroupName {
    if (!self.backdropLayer) return;
    SEL setGroupSel = NSSelectorFromString(@"setGroupName:");
    if (![self.backdropLayer respondsToSelector:setGroupSel]) return;
    NSString *effectiveGroup = self.expandedOrDragging ? nil : self.backdropGroupName;
    ((void (*)(id, SEL, id))objc_msgSend)(self.backdropLayer, setGroupSel, effectiveGroup);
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

        // Apply adaptive backdrop scale (0.35 Eco/Throttled, 0.50 Balanced 120Hz, 0.75 High)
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
        NSString *filterName = CC27FilterNameFor(activeStyle, self.glassShape, isDark, self.refreshToggle);
        if (![filterName isEqualToString:self.appliedFilterName] || self.backdropLayer.filters.count == 0) {
            id filter = CC27CreateCAFilterWithType(filterName);
            if (filter) {
                self.backdropLayer.filters = @[filter];
                self.appliedFilterName = filterName;
            }
        }
        [self cc27_applyGroupName];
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
            // Graceful fallback while waiting for Userspace Reboot to load CC27Backboard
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
