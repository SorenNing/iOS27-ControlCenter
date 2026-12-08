#import "CC27TileView.h"
#import "CC27Assets.h"
#import "CC27ModuleCatalog.h"
#import "CC27ModuleHost.h"
#import "CC27ConnectivityBackend.h"
#import "CC27MediaCardView.h"
#import <objc/message.h>
#include <math.h>

// Forward declarations
static UIBezierPath *CC27CurvedResizeArcPath(CGRect bounds, CGFloat cornerRadius);
static void CC27StartJiggleAnimations(CALayer *layer, NSUInteger seed);
static void CC27StopJiggleAnimations(CALayer *layer);

// Draws the signature iOS 27.3 concentric curved resize handle hugging the bottom-right corner
static UIBezierPath *CC27CurvedResizeArcPath(CGRect bounds, CGFloat cornerRadius) {
    CGFloat w = bounds.size.width;
    CGFloat h = bounds.size.height;
    CGFloat r = MAX(14.0, MIN(cornerRadius, MIN(w, h) * 0.5));
    // Place handle arc slightly inside the corner curve
    CGFloat arcR = MAX(11.0, r - 6.0);
    CGPoint center = CGPointMake(w - r, h - r);
    // Bottom-right quadrant spans [0, pi/2]; use a crisp ~62-degree arc centered at 45 deg
    CGFloat startAngle = (CGFloat)(M_PI * 0.08);
    CGFloat endAngle   = (CGFloat)(M_PI * 0.42);
    return [UIBezierPath bezierPathWithArcCenter:center
                                          radius:arcR
                                      startAngle:startAngle
                                        endAngle:endAngle
                                       clockwise:YES];
}

static void CC27StartJiggleAnimations(CALayer *layer, NSUInteger seed) {
    if (!layer) return;
    if ([layer animationForKey:@"cc27.jiggle.rot"]) return;

    double phase = (double)(seed % 7) * 0.035;
    double angle = 0.022 + (double)(seed % 3) * 0.004;

    CAKeyframeAnimation *rot = [CAKeyframeAnimation animationWithKeyPath:@"transform.rotation.z"];
    rot.values = @[ @(-angle), @(angle), @(-angle) ];
    rot.duration = 0.25 + (double)(seed % 4) * 0.012;
    rot.repeatCount = HUGE_VALF;
    rot.autoreverses = NO;
    rot.beginTime = CACurrentMediaTime() + phase;
    rot.removedOnCompletion = NO;
    [layer addAnimation:rot forKey:@"cc27.jiggle.rot"];

    CAKeyframeAnimation *posY = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.y"];
    posY.values = @[ @(-0.8), @(0.8), @(-0.8) ];
    posY.duration = 0.27 + (double)(seed % 3) * 0.015;
    posY.repeatCount = HUGE_VALF;
    posY.beginTime = CACurrentMediaTime() + phase * 0.7;
    posY.removedOnCompletion = NO;
    [layer addAnimation:posY forKey:@"cc27.jiggle.y"];
}

static void CC27StopJiggleAnimations(CALayer *layer) {
    if (!layer) return;
    [layer removeAnimationForKey:@"cc27.jiggle.rot"];
    [layer removeAnimationForKey:@"cc27.jiggle.y"];
}

// Dedicated host container for adopted native modules: keeps subview pinned to tile bounds
// even if hidden CCUIModuleCollectionViewController runs a background layout pass.
@interface CC27NativeModuleHostView : UIView
@end

@implementation CC27NativeModuleHostView

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    if (CGRectIsEmpty(b)) return;
    for (UIView *sub in self.subviews) {
        if (!CGRectEqualToRect(sub.frame, b)) {
            sub.frame = b;
        }
    }
}

@end

@interface CC27TileView () <UIGestureRecognizerDelegate>
@property (nonatomic, copy) NSString *tileUid;
@property (nonatomic, copy) NSString *moduleId;
@property (nonatomic, assign) cc27::TileSourceKind sourceKind;
@property (nonatomic, assign) BOOL supportsResize;

@property (nonatomic, strong) UIView *contentClipView;
@property (nonatomic, strong) UIView *nativePlatterView;
@property (nonatomic, strong) UIView *nativeHostContainer;
@property (nonatomic, weak, nullable) UIView *adoptedModuleView;

// Custom content for StandaloneConnectivity / SystemAction / AppLauncher / fallback
@property (nonatomic, strong) UIView *customContentView;
@property (nonatomic, strong) UIView *iconBadgeView;
@property (nonatomic, strong) UIImageView *iconImageView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UIImageView *chevronView;

// Full Media Card
@property (nonatomic, strong, nullable) CC27MediaCardView *mediaCardView;

// Editing Chrome (placed outside contentClipView so '-' badge is never clipped!)
@property (nonatomic, strong) UIButton *deleteButton;
@property (nonatomic, strong) UIView *resizeHitView;
@property (nonatomic, strong) CAShapeLayer *resizeArcLayer;

// Gestures
@property (nonatomic, strong) UITapGestureRecognizer *tapGesture;
@property (nonatomic, strong) UILongPressGestureRecognizer *longPressGesture;
@property (nonatomic, strong) UIPanGestureRecognizer *resizePanGesture;
@end

@implementation CC27TileView

- (instancetype)initWithTileRecord:(const cc27::TileRecord &)record {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _tileUid = [NSString stringWithUTF8String:record.uid.c_str()] ?: NSUUID.UUID.UUIDString;
        _moduleId = [NSString stringWithUTF8String:record.moduleId.c_str()] ?: @"";
        _sourceKind = record.sourceKind;
        _gridRect = record.rect;
        _supportsResize = (record.supportedSizes.size() > 1);

        self.clipsToBounds = NO;
        self.backgroundColor = UIColor.clearColor;

        // Inner clipped tile body
        _contentClipView = [[UIView alloc] initWithFrame:CGRectZero];
        _contentClipView.clipsToBounds = YES;
        _contentClipView.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_contentClipView];

        if (_sourceKind == cc27::TileSourceKind::MediaCard) {
            _mediaCardView = [[CC27MediaCardView alloc] initWithFrame:CGRectZero];
            [_contentClipView addSubview:_mediaCardView];
        } else {
            _nativePlatterView = CC27CreateNativePlatterView();
            [_contentClipView addSubview:_nativePlatterView];

            _nativeHostContainer = [[CC27NativeModuleHostView alloc] initWithFrame:CGRectZero];
            _nativeHostContainer.backgroundColor = UIColor.clearColor;
            _nativeHostContainer.clipsToBounds = YES;
            _nativeHostContainer.layer.cornerCurve = kCACornerCurveContinuous;
            [_contentClipView addSubview:_nativeHostContainer];

            [self buildCustomContentView];
        }

        [self buildEditingChrome];
        [self installGestures];
        [self refreshContentState];
    }
    return self;
}

- (void)buildCustomContentView {
    _customContentView = [[UIView alloc] initWithFrame:CGRectZero];
    _customContentView.backgroundColor = UIColor.clearColor;
    [_contentClipView addSubview:_customContentView];

    _iconBadgeView = [[UIView alloc] initWithFrame:CGRectZero];
    _iconBadgeView.clipsToBounds = YES;
    _iconBadgeView.userInteractionEnabled = NO;
    [_customContentView addSubview:_iconBadgeView];

    _iconImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
    _iconImageView.contentMode = UIViewContentModeScaleAspectFit;
    _iconImageView.tintColor = UIColor.whiteColor;
    _iconImageView.userInteractionEnabled = NO;
    [_iconBadgeView addSubview:_iconImageView];

    _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    _titleLabel.textColor = UIColor.whiteColor;
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleLabel.userInteractionEnabled = NO;
    [_customContentView addSubview:_titleLabel];

    _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _subtitleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
    _subtitleLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.68];
    _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _subtitleLabel.userInteractionEnabled = NO;
    [_customContentView addSubview:_subtitleLabel];

    _chevronView = [[UIImageView alloc] initWithImage:CC27LoadIconImage(@"chevron.right", nil, 13.0, UIImageSymbolWeightSemibold)];
    _chevronView.tintColor = [UIColor colorWithWhite:1.0 alpha:0.42];
    _chevronView.contentMode = UIViewContentModeScaleAspectFit;
    _chevronView.hidden = YES;
    [_customContentView addSubview:_chevronView];
}

- (void)buildEditingChrome {
    // Top-left '-' delete button (iOS 27.3 style)
    _deleteButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _deleteButton.hidden = YES;
    _deleteButton.alpha = 0.0;
    UIView *badge = [[UIView alloc] initWithFrame:CGRectMake(9.0, 9.0, 26.0, 26.0)];
    badge.userInteractionEnabled = NO;
    badge.backgroundColor = [UIColor colorWithWhite:0.78 alpha:0.88];
    badge.layer.cornerRadius = 13.0;
    badge.layer.shadowColor = UIColor.blackColor.CGColor;
    badge.layer.shadowOpacity = 0.28;
    badge.layer.shadowRadius = 4.0;
    badge.layer.shadowOffset = CGSizeMake(0.0, 1.0);
    UIView *minusBar = [[UIView alloc] initWithFrame:CGRectMake(7.0, 11.75, 12.0, 2.5)];
    minusBar.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.95];
    minusBar.layer.cornerRadius = 1.25;
    [badge addSubview:minusBar];
    [_deleteButton addSubview:badge];
    [_deleteButton addTarget:self action:@selector(onDeleteTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_deleteButton];

    // Bottom-right 27.3 curved resize handle
    _resizeArcLayer = [CAShapeLayer layer];
    _resizeArcLayer.fillColor = UIColor.clearColor.CGColor;
    _resizeArcLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.92].CGColor;
    _resizeArcLayer.lineWidth = kCC27ResizeHandleArcWidth;
    _resizeArcLayer.lineCap = kCALineCapRound;
    _resizeArcLayer.shadowColor = UIColor.blackColor.CGColor;
    _resizeArcLayer.shadowOpacity = 0.45;
    _resizeArcLayer.shadowRadius = 3.0;
    _resizeArcLayer.shadowOffset = CGSizeMake(0.0, 1.0);
    _resizeArcLayer.hidden = YES;
    [self.layer addSublayer:_resizeArcLayer];

    _resizeHitView = [[UIView alloc] initWithFrame:CGRectZero];
    _resizeHitView.backgroundColor = UIColor.clearColor;
    _resizeHitView.hidden = YES;
    [self addSubview:_resizeHitView];

    _resizePanGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onResizePan:)];
    _resizePanGesture.delegate = self;
    _resizePanGesture.cancelsTouchesInView = YES;
    [_resizeHitView addGestureRecognizer:_resizePanGesture];
}

- (void)installGestures {
    // Tap gesture for non-native tiles (StandaloneConnectivity / SystemAction / AppLauncher / fallback)
    _tapGesture = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onTileTapped)];
    _tapGesture.delegate = self;
    _tapGesture.cancelsTouchesInView = NO;
    [_contentClipView addGestureRecognizer:_tapGesture];

    // Long press gesture:
    //  - In Edit mode: short 0.14s hold starts fluid drag-to-reorder / cross-page drag!
    //  - In Normal mode: 0.45s hold on StandaloneConnectivity opens expanded menu; on other custom tiles enters edit mode!
    _longPressGesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onTileLongPress:)];
    _longPressGesture.minimumPressDuration = 0.45;
    _longPressGesture.delegate = self;
    _longPressGesture.cancelsTouchesInView = NO;
    [self addGestureRecognizer:_longPressGesture];
}

- (void)setEditing:(BOOL)editing {
    if (_editing == editing) return;
    _editing = editing;

    // Fast pickup in edit mode so drag-and-drop feels instantaneous!
    self.longPressGesture.minimumPressDuration = editing ? 0.14 : 0.45;
    self.longPressGesture.cancelsTouchesInView = editing;

    // Disable native module interaction while editing so drags/resizes never misfire toggles
    if (self.adoptedModuleView) {
        self.adoptedModuleView.userInteractionEnabled = !editing;
    }
    if (self.mediaCardView) {
        [self.mediaCardView setEditingActive:editing];
    }

    self.deleteButton.hidden = NO;
    BOOL showHandle = editing && self.supportsResize;
    self.resizeHitView.hidden = !showHandle;
    self.resizeArcLayer.hidden = !showHandle;

    [UIView animateWithDuration:0.22 animations:^{
        self.deleteButton.alpha = editing ? 1.0 : 0.0;
    } completion:^(__unused BOOL finished) {
        if (!self.editing) {
            self.deleteButton.hidden = YES;
        }
    }];

    if (editing) {
        CC27StartJiggleAnimations(self.contentClipView.layer, self.tileUid.hash);
    } else {
        CC27StopJiggleAnimations(self.contentClipView.layer);
    }
    [self setNeedsLayout];
}

- (void)applyGridRect:(cc27::GridRect)rect animated:(BOOL)animated {
    self.gridRect = rect;
    if (animated) {
        [UIView animateWithDuration:0.26
                              delay:0.0
             usingSpringWithDamping:0.82
              initialSpringVelocity:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            [self setNeedsLayout];
            [self layoutIfNeeded];
        } completion:nil];
    } else {
        [self setNeedsLayout];
    }
}

- (void)refreshContentState {
    if (self.sourceKind == cc27::TileSourceKind::MediaCard) {
        [self.mediaCardView refreshNowPlaying];
        return;
    }

    if (self.sourceKind == cc27::TileSourceKind::NativeModule) {
        UIView *adopted = [CC27ModuleHost.sharedHost adoptModuleViewForModuleId:self.moduleId
                                                                       ownerTag:self.tileUid
                                                                     targetHost:self.nativeHostContainer];
        self.adoptedModuleView = adopted;
        if (adopted) {
            adopted.userInteractionEnabled = !self.editing;
            self.nativeHostContainer.hidden = NO;
            self.customContentView.hidden = YES;
            self.nativePlatterView.hidden = YES; // Native module brings its own authentic MTMaterialView!
            [self setNeedsLayout];
            return;
        }
        // Fallback while system module loads or if duplicated
        self.nativeHostContainer.hidden = YES;
        self.customContentView.hidden = NO;
        self.nativePlatterView.hidden = NO;
    }

    // Configure custom visual content (StandaloneConnectivity / SystemAction / AppLauncher / Native fallback)
    CC27CatalogItem *item = [CC27ModuleCatalog.sharedCatalog itemForModuleId:self.moduleId];
    if (self.sourceKind == cc27::TileSourceKind::StandaloneConnectivity) {
        CC27ConnectivitySnapshot *snap = [CC27ConnectivityBackend.sharedBackend snapshotForModuleId:self.moduleId];
        self.titleLabel.text = snap.title;
        self.subtitleLabel.text = snap.subtitle;

        BOOL is1x1 = (self.gridRect.cols == 1 && self.gridRect.rows == 1);
        CGFloat iconPt = is1x1 ? 26.0 : 21.0;
        UIImage *icon = CC27LoadIconImage(item.symbolName, item.pdfName, iconPt, UIImageSymbolWeightSemibold);
        self.iconImageView.image = icon;

        if (is1x1) {
            self.iconBadgeView.backgroundColor = snap.active ? snap.activeColor : UIColor.clearColor;
            self.iconImageView.tintColor = UIColor.whiteColor;
        } else {
            self.iconBadgeView.backgroundColor = snap.active ? snap.activeColor : [UIColor colorWithWhite:1.0 alpha:0.16];
            self.iconImageView.tintColor = UIColor.whiteColor;
        }
        self.chevronView.hidden = !(self.gridRect.cols >= 4 && self.gridRect.rows == 1);
    } else {
        NSString *name = item.displayName ?: self.moduleId;
        self.titleLabel.text = name;
        self.subtitleLabel.text = (self.sourceKind == cc27::TileSourceKind::AppLauncher) ? @"快捷打开" : @"轻点运行";
        CGFloat iconPt = (self.gridRect.cols == 1 && self.gridRect.rows == 1) ? 25.0 : 21.0;
        self.iconImageView.image = item ? [item previewIconWithPointSize:iconPt]
                                        : CC27LoadIconImage(@"square.grid.2x2.fill", nil, iconPt, UIImageSymbolWeightSemibold);
        self.iconImageView.tintColor = UIColor.whiteColor;
        self.iconBadgeView.backgroundColor = (self.gridRect.cols == 1 && self.gridRect.rows == 1)
            ? UIColor.clearColor
            : [(item.accentColor ?: UIColor.systemBlueColor) colorWithAlphaComponent:0.85];
        self.chevronView.hidden = YES;
    }
    [self setNeedsLayout];
}

- (void)detachHostedModule {
    if (self.sourceKind == cc27::TileSourceKind::NativeModule) {
        [CC27ModuleHost.sharedHost releaseModuleViewForModuleId:self.moduleId ownerTag:self.tileUid];
        self.adoptedModuleView = nil;
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    CGFloat w = b.size.width;
    CGFloat h = b.size.height;
    if (w <= 1.0 || h <= 1.0) return;

    CGFloat radius = (CGFloat)CC27CornerRadiusForTile(w, h, self.gridRect.cols, self.gridRect.rows);
    self.contentClipView.frame = b;
    self.contentClipView.layer.cornerRadius = radius;

    if (self.mediaCardView) {
        self.mediaCardView.frame = b;
    }
    if (self.nativePlatterView) {
        self.nativePlatterView.frame = b;
    }
    if (self.nativeHostContainer) {
        self.nativeHostContainer.frame = b;
        self.nativeHostContainer.layer.cornerRadius = radius;
        if (self.adoptedModuleView && self.adoptedModuleView.superview == self.nativeHostContainer) {
            self.adoptedModuleView.frame = self.nativeHostContainer.bounds;
            UIViewController *cvc = [CC27ModuleHost.sharedHost containerViewControllerForModuleId:self.moduleId];
            if (cvc) {
                @try {
                    id ccv = [cvc valueForKey:@"contentContainerView"];
                    if (ccv && [ccv respondsToSelector:@selector(setCompactContinuousCornerRadius:)]) {
                        ((void (*)(id, SEL, CGFloat))objc_msgSend)(ccv, @selector(setCompactContinuousCornerRadius:), radius);
                    }
                    id contentVC = [cvc valueForKey:@"contentViewController"];
                    if (contentVC && [contentVC respondsToSelector:@selector(setCompactContinuousCornerRadius:)]) {
                        ((void (*)(id, SEL, CGFloat))objc_msgSend)(contentVC, @selector(setCompactContinuousCornerRadius:), radius);
                    }
                } @catch (__unused NSException *ex) {}
            }
        }
    }

    if (self.customContentView && !self.customContentView.hidden) {
        self.customContentView.frame = b;
        BOOL is1x1 = (self.gridRect.cols == 1 && self.gridRect.rows == 1);
        BOOL isRow = (self.gridRect.rows == 1 && self.gridRect.cols >= 2);

        if (is1x1) {
            self.iconBadgeView.frame = b;
            self.iconBadgeView.layer.cornerRadius = radius;
            CGFloat isz = MIN(w, h) * 0.44;
            self.iconImageView.frame = CGRectMake((w - isz) * 0.5, (h - isz) * 0.5, isz, isz);
            self.titleLabel.hidden = YES;
            self.subtitleLabel.hidden = YES;
            self.chevronView.hidden = YES;
        } else if (isRow) {
            CGFloat badgeSz = MIN(h - 16.0, 44.0);
            CGFloat pad = (h - badgeSz) * 0.5;
            self.iconBadgeView.frame = CGRectMake(pad, pad, badgeSz, badgeSz);
            self.iconBadgeView.layer.cornerRadius = badgeSz * 0.5;
            CGFloat isz = badgeSz * 0.54;
            self.iconImageView.frame = CGRectMake((badgeSz - isz) * 0.5, (badgeSz - isz) * 0.5, isz, isz);

            CGFloat rightReserve = self.chevronView.hidden ? 14.0 : 34.0;
            CGFloat tx = CGRectGetMaxX(self.iconBadgeView.frame) + 12.0;
            CGFloat tw = MAX(20.0, w - tx - rightReserve);
            self.titleLabel.hidden = NO;
            self.subtitleLabel.hidden = NO;
            self.titleLabel.font = [UIFont systemFontOfSize:(self.gridRect.cols >= 4 ? 15.0 : 13.5) weight:UIFontWeightSemibold];
            self.subtitleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
            self.titleLabel.frame = CGRectMake(tx, (h - 34.0) * 0.5, tw, 18.0);
            self.subtitleLabel.frame = CGRectMake(tx, CGRectGetMaxY(self.titleLabel.frame) + 1.0, tw, 15.0);
            if (!self.chevronView.hidden) {
                self.chevronView.frame = CGRectMake(w - 26.0, (h - 14.0) * 0.5, 14.0, 14.0);
            }
        } else {
            // 2x2 / 1x2 / 4x2 card layout
            CGFloat pad = 14.0;
            CGFloat badgeSz = 42.0;
            self.iconBadgeView.frame = CGRectMake(pad, pad, badgeSz, badgeSz);
            self.iconBadgeView.layer.cornerRadius = badgeSz * 0.5;
            CGFloat isz = badgeSz * 0.54;
            self.iconImageView.frame = CGRectMake((badgeSz - isz) * 0.5, (badgeSz - isz) * 0.5, isz, isz);

            self.titleLabel.hidden = NO;
            self.subtitleLabel.hidden = (h < 100.0);
            self.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
            self.subtitleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular];
            CGFloat bottomY = h - pad;
            if (!self.subtitleLabel.hidden) {
                self.subtitleLabel.frame = CGRectMake(pad, bottomY - 16.0, w - pad * 2.0, 16.0);
                self.titleLabel.frame = CGRectMake(pad, CGRectGetMinY(self.subtitleLabel.frame) - 20.0, w - pad * 2.0, 19.0);
            } else {
                self.titleLabel.frame = CGRectMake(pad, bottomY - 20.0, w - pad * 2.0, 20.0);
            }
            self.chevronView.hidden = YES;
        }
    }

    // Editing chrome frames
    self.deleteButton.frame = CGRectMake(-12.0, -12.0, 44.0, 44.0);
    CGFloat hit = (CGFloat)kCC27ResizeHandleHitSize;
    self.resizeHitView.frame = CGRectMake(w - hit + 8.0, h - hit + 8.0, hit, hit);
    self.resizeArcLayer.frame = b;
    self.resizeArcLayer.path = CC27CurvedResizeArcPath(b, radius).CGPath;
}

// Allow taps on the slightly protruding top-left '-' button and bottom-right resize handle
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.editing) {
        if (!self.deleteButton.hidden && CGRectContainsPoint(self.deleteButton.frame, point)) {
            return self.deleteButton;
        }
        if (!self.resizeHitView.hidden && CGRectContainsPoint(self.resizeHitView.frame, point)) {
            return self.resizeHitView;
        }
    }
    return [super hitTest:point withEvent:event];
}

#pragma mark - Actions & Gestures

- (void)onDeleteTapped {
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [h impactOccurred];
    [self.delegate tileViewDidRequestDelete:self];
}

- (void)onTileTapped {
    if (self.editing) return;
    if (self.sourceKind == cc27::TileSourceKind::NativeModule && self.adoptedModuleView) {
        // Real hosted module handles its own tap directly
        return;
    }

    // Spring bounce tactile feedback matching 27.3
    [UIView animateWithDuration:0.10 animations:^{
        self.contentClipView.transform = CGAffineTransformMakeScale(0.94, 0.94);
    } completion:^(__unused BOOL finished) {
        [UIView animateWithDuration:0.26 delay:0.0 usingSpringWithDamping:0.65 initialSpringVelocity:0.0 options:0 animations:^{
            self.contentClipView.transform = CGAffineTransformIdentity;
        } completion:nil];
    }];

    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [h impactOccurred];

    if (self.sourceKind == cc27::TileSourceKind::StandaloneConnectivity) {
        __weak __typeof__(self) weakSelf = self;
        [CC27ConnectivityBackend.sharedBackend toggleModuleId:self.moduleId completion:^{
            [weakSelf refreshContentState];
        }];
    } else if (self.sourceKind == cc27::TileSourceKind::SystemAction) {
        if ([self.moduleId isEqualToString:@"cc27.action.lockscreen"]) {
            [CC27ModuleHost lockDeviceNow];
        } else if ([self.moduleId isEqualToString:@"cc27.action.powermenu"]) {
            UIViewController *p = [self.delegate presenterForTileView:self];
            [CC27ModuleHost triggerNativePowerDownFrom:p];
        } else if ([self.moduleId isEqualToString:@"cc27.action.respring"]) {
            [CC27ModuleHost respringSpringBoard];
        }
    } else if (self.sourceKind == cc27::TileSourceKind::AppLauncher) {
        CC27CatalogItem *item = [CC27ModuleCatalog.sharedCatalog itemForModuleId:self.moduleId];
        if (item.launchBundleId.length) {
            [CC27ModuleHost openAppWithBundleId:item.launchBundleId];
        }
    } else if (self.sourceKind == cc27::TileSourceKind::NativeModule) {
        // Fallback tile: ask system repository to instantiate module
        [CC27ModuleHost.sharedHost ensureSystemModuleLoaded:self.moduleId];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self refreshContentState];
        });
    }
}

- (void)onTileLongPress:(UILongPressGestureRecognizer *)gr {
    if (self.editing) {
        switch (gr.state) {
            case UIGestureRecognizerStateBegan:
                [self.delegate tileView:self dragDidBegin:gr];
                break;
            case UIGestureRecognizerStateChanged:
                [self.delegate tileView:self dragDidChange:gr];
                break;
            case UIGestureRecognizerStateEnded:
            case UIGestureRecognizerStateCancelled:
            case UIGestureRecognizerStateFailed:
                [self.delegate tileView:self dragDidEnd:gr];
                break;
            default:
                break;
        }
        return;
    }

    if (gr.state != UIGestureRecognizerStateBegan) return;

    // Normal mode long-press:
    //  - StandaloneConnectivity opens its real 27.3 expanded options sheet
    //  - NativeModule lets its own native CCUIContentModuleContainerViewController handle long-press expansion!
    if (self.sourceKind == cc27::TileSourceKind::StandaloneConnectivity) {
        UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [h impactOccurred];
        UIViewController *presenter = [self.delegate presenterForTileView:self];
        __weak __typeof__(self) weakSelf = self;
        [CC27ConnectivityBackend.sharedBackend presentExpandedMenuForModuleId:self.moduleId
                                                               fromController:presenter
                                                                   completion:^{
            [weakSelf refreshContentState];
        }];
    } else if (self.sourceKind != cc27::TileSourceKind::NativeModule) {
        [self.delegate tileViewDidRequestEnterEditMode:self];
    }
}

- (void)onResizePan:(UIPanGestureRecognizer *)pan {
    if (!self.editing || !self.supportsResize) return;
    switch (pan.state) {
        case UIGestureRecognizerStateBegan:
            [self.delegate tileView:self resizeDidBeginAtPoint:[pan locationInView:nil]];
            break;
        case UIGestureRecognizerStateChanged:
            [self.delegate tileView:self resizeDidChangeTranslation:[pan translationInView:self.superview]];
            break;
        case UIGestureRecognizerStateEnded:
            [self.delegate tileView:self resizeDidEnd:NO];
            break;
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            [self.delegate tileView:self resizeDidEnd:YES];
            break;
        default:
            break;
    }
}

#pragma mark - UIGestureRecognizerDelegate

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gr {
    if (gr == self.longPressGesture && !self.editing) {
        // Never intercept native CCUIContentModuleContainerViewController's own long-press expansion!
        if (self.sourceKind == cc27::TileSourceKind::NativeModule && self.adoptedModuleView) {
            return NO;
        }
    }
    if (gr == self.tapGesture) {
        if (self.editing) return NO;
        if (self.sourceKind == cc27::TileSourceKind::NativeModule && self.adoptedModuleView) {
            return NO;
        }
        if (self.sourceKind == cc27::TileSourceKind::MediaCard) {
            return NO;
        }
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr shouldReceiveTouch:(UITouch *)touch {
    if (self.editing && gr == self.longPressGesture) {
        CGPoint pt = [touch locationInView:self];
        if (!self.deleteButton.hidden && CGRectContainsPoint(self.deleteButton.frame, pt)) return NO;
        if (!self.resizeHitView.hidden && CGRectContainsPoint(self.resizeHitView.frame, pt)) return NO;
    }
    return YES;
}

@end
