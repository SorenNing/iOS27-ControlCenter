#import "CC27LayoutEngine.h"
#import "CC27GlassSurface.h"
#import "CC27Preferences.h"
#import <CoreFoundation/CoreFoundation.h>
#import <QuartzCore/QuartzCore.h>
#include <unistd.h>

static void CC27ResetLayoutDarwinCallback(CFNotificationCenterRef, void *, CFStringRef, const void *, CFDictionaryRef);

@implementation CC27GridTileItem
@end

@implementation CC27PageModel
@end

@interface CC27LayoutStore ()
@property (nonatomic, strong) NSMutableArray<CC27PageModel *> *mutablePages;
@end

@implementation CC27LayoutStore

+ (instancetype)sharedStore {
    static CC27LayoutStore *sStore = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sStore = [[CC27LayoutStore alloc] init];
    });
    return sStore;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _mutablePages = [NSMutableArray array];
        [self loadOrBuildDefaults];
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            (__bridge const void *)self,
            &CC27ResetLayoutDarwinCallback,
            CFSTR(CC27_NOTIFY_RESET_LAYOUT),
            nullptr,
            CFNotificationSuspensionBehaviorDeliverImmediately);
    }
    return self;
}

- (NSArray<CC27PageModel *> *)pages {
    return [self.mutablePages copy];
}

- (void)loadOrBuildDefaults {
    [self.mutablePages removeAllObjects];
    NSString *path = @CC27_LAYOUT_STATE_PATH;
    NSArray *saved = [NSArray arrayWithContentsOfFile:path];
    if ([saved isKindOfClass:NSArray.class] && saved.count >= 2) {
        for (NSDictionary *pd in saved) {
            if (![pd isKindOfClass:NSDictionary.class]) continue;
            CC27PageModel *page = [CC27PageModel new];
            page.title = [pd[@"title"] isKindOfClass:NSString.class] ? pd[@"title"] : @"页面";
            page.symbolName = [pd[@"symbol"] isKindOfClass:NSString.class] ? pd[@"symbol"] : @"circle.grid.2x2";
            page.tiles = [NSMutableArray array];
            NSArray *tilesArr = pd[@"tiles"];
            if ([tilesArr isKindOfClass:NSArray.class]) {
                for (NSDictionary *td in tilesArr) {
                    if (![td isKindOfClass:NSDictionary.class]) continue;
                    CC27GridTileItem *item = [CC27GridTileItem new];
                    item.identifier = [td[@"id"] isKindOfClass:NSString.class] ? td[@"id"] : NSUUID.UUID.UUIDString;
                    item.controlKind = (CC27ControlKind)[td[@"kind"] integerValue];
                    CC27GridRect r = {
                        (uint8_t)[td[@"col"] unsignedIntValue],
                        (uint8_t)[td[@"row"] unsignedIntValue],
                        (uint8_t)[td[@"cols"] unsignedIntValue],
                        (uint8_t)[td[@"rows"] unsignedIntValue],
                    };
                    if (CC27GridRectFits(r)) {
                        item.rect = r;
                        [page.tiles addObject:item];
                    }
                }
            }
            [self.mutablePages addObject:page];
        }
        if (self.mutablePages.count >= 2) return;
    }
    [self buildDefaultPages];
}

- (void)buildDefaultPages {
    [self.mutablePages removeAllObjects];

    // Page 0: Favorites (hosts system iOS 17 CC modules wrapped in 27.3 Liquid Glass)
    CC27PageModel *fav = [CC27PageModel new];
    fav.title = @"常用";
    fav.symbolName = @"heart.fill";
    fav.tiles = [NSMutableArray array];
    [self.mutablePages addObject:fav];

    // Page 1: Connectivity (independent 27.3 controls missing as standalone tiles on iOS 17)
    CC27PageModel *conn = [CC27PageModel new];
    conn.title = @"连接";
    conn.symbolName = @"antenna.radiowaves.left.and.right";
    conn.tiles = [NSMutableArray array];
    const struct { const char *ident; CC27ControlKind kind; CC27GridRect r; } connDefaults[] = {
        { "cc27.airplane",  CC27ControlKindAirplane,  {0, 0, 2, 1} },
        { "cc27.airdrop",   CC27ControlKindAirDrop,   {2, 0, 2, 1} },
        { "cc27.wifi",      CC27ControlKindWiFi,      {0, 1, 2, 2} },
        { "cc27.bluetooth", CC27ControlKindBluetooth, {2, 1, 2, 2} },
        { "cc27.cellular",  CC27ControlKindCellular,  {0, 3, 2, 1} },
        { "cc27.hotspot",   CC27ControlKindHotspot,   {2, 3, 2, 1} },
    };
    for (const auto &d : connDefaults) {
        CC27GridTileItem *t = [CC27GridTileItem new];
        t.identifier = [NSString stringWithUTF8String:d.ident];
        t.controlKind = d.kind;
        t.rect = d.r;
        [conn.tiles addObject:t];
    }
    [self.mutablePages addObject:conn];

    // Page 2: Quick Utilities (Low Power, Dark Mode, Orientation Lock, Power)
    CC27PageModel *util = [CC27PageModel new];
    util.title = @"快捷";
    util.symbolName = @"slider.horizontal.3";
    util.tiles = [NSMutableArray array];
    const struct { const char *ident; CC27ControlKind kind; CC27GridRect r; } utilDefaults[] = {
        { "cc27.lowpower",    CC27ControlKindLowPower,        {0, 0, 2, 1} },
        { "cc27.darkmode",    CC27ControlKindDarkMode,        {2, 0, 2, 1} },
        { "cc27.orientation", CC27ControlKindOrientationLock, {0, 1, 2, 1} },
        { "cc27.power",       CC27ControlKindPowerMenu,       {2, 1, 2, 1} },
    };
    for (const auto &d : utilDefaults) {
        CC27GridTileItem *t = [CC27GridTileItem new];
        t.identifier = [NSString stringWithUTF8String:d.ident];
        t.controlKind = d.kind;
        t.rect = d.r;
        [util.tiles addObject:t];
    }
    [self.mutablePages addObject:util];
}

- (BOOL)tile:(CC27GridTileItem *)target fitsWithoutCollision:(CC27GridRect)candidate onPage:(CC27PageModel *)page {
    if (!CC27GridRectFits(candidate)) return NO;
    for (CC27GridTileItem *other in page.tiles) {
        if (other == target) continue;
        if (CC27GridRectsOverlap(candidate, other.rect)) return NO;
    }
    return YES;
}

- (BOOL)resizeTileWithIdentifier:(NSString *)identifier onPage:(NSUInteger)pageIndex toCols:(uint8_t)cols rows:(uint8_t)rows {
    if (pageIndex >= self.mutablePages.count || !CC27IsSupportedTileSize(cols, rows)) return NO;
    CC27PageModel *page = self.mutablePages[pageIndex];
    CC27GridTileItem *target = nil;
    for (CC27GridTileItem *t in page.tiles) {
        if ([t.identifier isEqualToString:identifier]) {
            target = t;
            break;
        }
    }
    if (!target) return NO;

    uint8_t col = target.rect.col;
    if ((uint32_t)col + cols > CC27_GRID_COLUMNS) {
        col = (uint8_t)(CC27_GRID_COLUMNS - cols);
    }
    CC27GridRect candidate = { col, target.rect.row, cols, rows };
    if ([self tile:target fitsWithoutCollision:candidate onPage:page]) {
        target.rect = candidate;
        [self save];
        return YES;
    }

    // Reflow: find nearest non-overlapping slot on the 4-column grid
    for (uint8_t r = 0; r + rows <= CC27_GRID_MAX_ROWS; ++r) {
        for (uint8_t c = 0; c + cols <= CC27_GRID_COLUMNS; ++c) {
            CC27GridRect slot = { c, r, cols, rows };
            if ([self tile:target fitsWithoutCollision:slot onPage:page]) {
                target.rect = slot;
                [self save];
                return YES;
            }
        }
    }
    return NO;
}

- (BOOL)addControlKind:(CC27ControlKind)kind toPage:(NSUInteger)pageIndex {
    if (pageIndex >= self.mutablePages.count) return NO;
    CC27PageModel *page = self.mutablePages[pageIndex];
    for (uint8_t r = 0; r < CC27_GRID_MAX_ROWS; ++r) {
        for (uint8_t c = 0; c < CC27_GRID_COLUMNS; ++c) {
            CC27GridRect slot = { c, r, 1, 1 };
            if ([self tile:nil fitsWithoutCollision:slot onPage:page]) {
                CC27GridTileItem *item = [CC27GridTileItem new];
                item.identifier = [NSString stringWithFormat:@"cc27.user.%@", NSUUID.UUID.UUIDString];
                item.controlKind = kind;
                item.rect = slot;
                [page.tiles addObject:item];
                [self save];
                return YES;
            }
        }
    }
    return NO;
}

- (void)removeTileWithIdentifier:(NSString *)identifier onPage:(NSUInteger)pageIndex {
    if (pageIndex >= self.mutablePages.count) return;
    CC27PageModel *page = self.mutablePages[pageIndex];
    NSIndexSet *idx = [page.tiles indexesOfObjectsPassingTest:^BOOL(CC27GridTileItem *obj, __unused NSUInteger i, __unused BOOL *stop) {
        return [obj.identifier isEqualToString:identifier];
    }];
    if (idx.count > 0) {
        [page.tiles removeObjectsAtIndexes:idx];
        [self save];
    }
}

- (void)resetToDefaults {
    unlink(CC27_LAYOUT_STATE_PATH);
    [self buildDefaultPages];
    [self save];
}

- (void)save {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:self.mutablePages.count];
    for (CC27PageModel *p in self.mutablePages) {
        NSMutableArray *tiles = [NSMutableArray arrayWithCapacity:p.tiles.count];
        for (CC27GridTileItem *t in p.tiles) {
            [tiles addObject:@{
                @"id": t.identifier ?: @"",
                @"kind": @(t.controlKind),
                @"col": @(t.rect.col),
                @"row": @(t.rect.row),
                @"cols": @(t.rect.cols),
                @"rows": @(t.rect.rows),
            }];
        }
        [arr addObject:@{
            @"title": p.title ?: @"",
            @"symbol": p.symbolName ?: @"",
            @"tiles": tiles,
        }];
    }
    [arr writeToFile:@CC27_LAYOUT_STATE_PATH atomically:YES];
}

@end

static void CC27ResetLayoutDarwinCallback(CFNotificationCenterRef, void *observer, CFStringRef, const void *, CFDictionaryRef) {
    CC27LayoutStore *store = (__bridge CC27LayoutStore *)observer;
    dispatch_async(dispatch_get_main_queue(), ^{
        [store resetToDefaults];
    });
}

// ============================================================================
// CC27HeaderOverlayView: 27.3 top-left '+' & top-right Power Liquid Glass orbs
// ============================================================================

@interface CC27HeaderOverlayView ()
@property (nonatomic, strong) UIButton *addButton;
@property (nonatomic, strong) UIButton *powerButton;
@property (nonatomic, strong) CC27GlassSurfaceView *addGlass;
@property (nonatomic, strong) CC27GlassSurfaceView *powerGlass;
@end

@implementation CC27HeaderOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;

        _addGlass = [[CC27GlassSurfaceView alloc] initWithStyle:CC27GlassStyleFrost shape:CC27GlassShapeCircle];
        _addGlass.backdropGroupName = kCC27GridSharedBackdropGroupName;
        _addButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _addButton.tintColor = UIColor.whiteColor;
        [_addButton setImage:[UIImage systemImageNamed:@"plus"] forState:UIControlStateNormal];
        [_addButton insertSubview:_addGlass atIndex:0];
        [_addButton addTarget:self action:@selector(cc27_addTapped) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_addButton];

        _powerGlass = [[CC27GlassSurfaceView alloc] initWithStyle:CC27GlassStyleFrost shape:CC27GlassShapeCircle];
        _powerGlass.backdropGroupName = kCC27GridSharedBackdropGroupName;
        _powerButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _powerButton.tintColor = UIColor.whiteColor;
        [_powerButton setImage:[CC27ControlActions glyphImageForKind:CC27ControlKindPowerMenu active:NO pointSize:17.0]
                      forState:UIControlStateNormal];
        [_powerButton insertSubview:_powerGlass atIndex:0];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(cc27_powerLongPressed:)];
        lp.minimumPressDuration = 0.35;
        [_powerButton addGestureRecognizer:lp];
        [_powerButton addTarget:self action:@selector(cc27_powerTapped) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_powerButton];
    }
    return self;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    return (v == self) ? nil : v;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat btnSize = 36.0;
    CGFloat y = MAX((self.bounds.size.height - btnSize) * 0.5, 0.0);
    self.addButton.frame = CGRectMake(20.0, y, btnSize, btnSize);
    self.addGlass.frame = self.addButton.bounds;
    self.powerButton.frame = CGRectMake(self.bounds.size.width - 20.0 - btnSize, y, btnSize, btnSize);
    self.powerGlass.frame = self.powerButton.bounds;
}

- (void)setEditing:(BOOL)editing {
    _editing = editing;
    NSString *sym = editing ? @"checkmark" : @"plus";
    [self.addButton setImage:[UIImage systemImageNamed:sym] forState:UIControlStateNormal];
}

- (void)refreshGlass {
    [self.addGlass refreshAppearanceAndPerformance];
    [self.powerGlass refreshAppearanceAndPerformance];
}

- (void)cc27_addTapped {
    if (self.onTapAddButton) self.onTapAddButton();
}

- (void)cc27_powerTapped {
    UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [g impactOccurred];
}

- (void)cc27_powerLongPressed:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleHeavy];
    [g impactOccurredWithIntensity:kCC27ResizeHapticIntensity];
    if (self.onTriggerPowerButton) self.onTriggerPowerButton();
}

@end

// ============================================================================
// CC27PageRailView: 27.3 Right-Edge Vertical Page Indicator Pill
// ============================================================================

@interface CC27PageRailView ()
@property (nonatomic, strong) CC27GlassSurfaceView *railGlass;
@property (nonatomic, strong) NSMutableArray<UIButton *> *pageButtons;
@end

@implementation CC27PageRailView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _pageButtons = [NSMutableArray array];
        _railGlass = [[CC27GlassSurfaceView alloc] initWithStyle:CC27GlassStyleSubdued shape:CC27GlassShapeCapsule];
        _railGlass.backdropGroupName = kCC27GridSharedBackdropGroupName;
        [self addSubview:_railGlass];
    }
    return self;
}

- (void)configureWithPages:(NSArray<CC27PageModel *> *)pages {
    for (UIButton *b in self.pageButtons) [b removeFromSuperview];
    [self.pageButtons removeAllObjects];

    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:13.0
                                                                                      weight:UIImageSymbolWeightSemibold];
    for (NSUInteger i = 0; i < pages.count; ++i) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.tag = (NSInteger)i;
        UIImage *img = [UIImage systemImageNamed:pages[i].symbolName withConfiguration:cfg];
        [b setImage:img forState:UIControlStateNormal];
        [b addTarget:self action:@selector(cc27_pageTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:b];
        [self.pageButtons addObject:b];
    }
    [self cc27_updateSelectionVisuals];
    [self setNeedsLayout];
}

- (void)setSelectedPageIndex:(NSUInteger)selectedPageIndex {
    _selectedPageIndex = selectedPageIndex;
    [self cc27_updateSelectionVisuals];
}

- (void)cc27_updateSelectionVisuals {
    for (NSUInteger i = 0; i < self.pageButtons.count; ++i) {
        UIButton *b = self.pageButtons[i];
        BOOL sel = (i == self.selectedPageIndex);
        b.tintColor = sel ? UIColor.whiteColor : [UIColor colorWithWhite:1.0 alpha:0.45];
        b.transform = sel ? CGAffineTransformMakeScale(1.12, 1.12) : CGAffineTransformIdentity;
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.railGlass.frame = self.bounds;
    CGFloat itemH = 30.0;
    CGFloat totalH = itemH * self.pageButtons.count;
    CGFloat y = (self.bounds.size.height - totalH) * 0.5;
    for (UIButton *b in self.pageButtons) {
        b.frame = CGRectMake(0.0, y, self.bounds.size.width, itemH);
        y += itemH;
    }
}

- (void)refreshGlass {
    [self.railGlass refreshAppearanceAndPerformance];
}

- (void)cc27_pageTapped:(UIButton *)sender {
    self.selectedPageIndex = (NSUInteger)sender.tag;
    UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleSoft];
    [g impactOccurred];
    if (self.onSelectPage) self.onSelectPage(self.selectedPageIndex);
}

@end

// ============================================================================
// CC27ResizeHandleView: 27.3 Curved Arc Resize Handle (SBHIconResizeHandle)
// ============================================================================

@interface CC27ResizeHandleView ()
@property (nonatomic, strong) CAShapeLayer *arcLayer;
@end

@implementation CC27ResizeHandleView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        _arcLayer = [CAShapeLayer layer];
        _arcLayer.fillColor = UIColor.clearColor.CGColor;
        _arcLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.88].CGColor;
        _arcLayer.lineCap = kCALineCapRound;
        // Scaled visually from SBHIconResizingSettings (resizeHandleLineWidth = 13pt hit stroke -> 4.5pt visual arc)
        _arcLayer.lineWidth = 4.5;
        [self.layer addSublayer:_arcLayer];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(cc27_pan:)];
        [self addGestureRecognizer:pan];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    CGFloat r = MIN(b.size.width, b.size.height) * 0.55;
    CGPoint center = CGPointMake(b.size.width - r - 4.0, b.size.height - r - 4.0);
    UIBezierPath *p = [UIBezierPath bezierPathWithArcCenter:center
                                                     radius:r
                                                 startAngle:0.12
                                                   endAngle:(CGFloat)M_PI_2 - 0.12
                                                  clockwise:YES];
    self.arcLayer.path = p.CGPath;
}

- (void)cc27_pan:(UIPanGestureRecognizer *)gr {
    CGPoint t = [gr translationInView:self.superview];
    BOOL ended = (gr.state == UIGestureRecognizerStateEnded || gr.state == UIGestureRecognizerStateCancelled);
    if (ended) {
        UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleRigid];
        [g impactOccurredWithIntensity:kCC27ResizeHapticIntensity];
    }
    if (self.onResizeDelta) self.onResizeDelta(t, ended);
}

@end

// ============================================================================
// CC27SecondaryPageOverlayView: Renders Pages 1+ (Connectivity / Utilities)
// ============================================================================

@interface CC27SecondaryPageOverlayView ()
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) NSMutableArray<CC27GlassSurfaceView *> *tileGlassViews;
@property (nonatomic, strong, nullable) CC27PageModel *currentPage;
@property (nonatomic, assign) NSUInteger currentPageIndex;
@end

@implementation CC27SecondaryPageOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _tileGlassViews = [NSMutableArray array];
        _scrollView = [[UIScrollView alloc] initWithFrame:frame];
        _scrollView.alwaysBounceVertical = YES;
        _scrollView.showsVerticalScrollIndicator = NO;
        [self addSubview:_scrollView];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.scrollView.frame = self.bounds;
    [self cc27_rebuildTiles];
}

- (void)setEditing:(BOOL)editing {
    _editing = editing;
    [self cc27_rebuildTiles];
}

- (void)displayPage:(CC27PageModel *)page pageIndex:(NSUInteger)pageIndex {
    self.currentPage = page;
    self.currentPageIndex = pageIndex;
    [self cc27_rebuildTiles];
}

- (void)cc27_rebuildTiles {
    for (UIView *v in [self.scrollView.subviews copy]) [v removeFromSuperview];
    [self.tileGlassViews removeAllObjects];
    if (!self.currentPage || CGRectIsEmpty(self.bounds)) return;

    CGFloat sidePad = 24.0;
    CGFloat gap = 14.0;
    CGFloat availW = MAX(self.bounds.size.width - sidePad * 2.0 - 24.0, 200.0);
    CGFloat cell = floor((availW - gap * (CC27_GRID_COLUMNS - 1)) / (CGFloat)CC27_GRID_COLUMNS);
    CGFloat maxY = 0.0;

    for (CC27GridTileItem *item in self.currentPage.tiles) {
        CGRect f = CGRectMake(
            sidePad + item.rect.col * (cell + gap),
            12.0 + item.rect.row * (cell + gap),
            item.rect.cols * cell + (item.rect.cols - 1) * gap,
            item.rect.rows * cell + (item.rect.rows - 1) * gap);
        maxY = MAX(maxY, CGRectGetMaxY(f));

        BOOL pill = CC27IsPillOrCircleShape(item.rect.cols, item.rect.rows);
        CC27GlassShape shape = (item.rect.cols == 1 && item.rect.rows == 1)
            ? CC27GlassShapeCircle : (pill ? CC27GlassShapeCapsule : CC27GlassShapeSquircle);
        CGFloat rad = CC27TileCornerRadiusPt(f.size.width, f.size.height, item.rect.cols, item.rect.rows);

        UIView *tile = [[UIView alloc] initWithFrame:f];
        CC27GlassSurfaceView *glass = [[CC27GlassSurfaceView alloc] initWithStyle:CC27CurrentSettings().glassStyle shape:shape];
        glass.frame = tile.bounds;
        glass.backdropGroupName = kCC27GridSharedBackdropGroupName;
        [glass applyCornerRadius:rad continuous:!pill];
        [tile addSubview:glass];
        [self.tileGlassViews addObject:glass];

        BOOL active = [CC27ControlActions isControlActive:item.controlKind];
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.frame = tile.bounds;
        btn.tintColor = active ? [CC27ControlActions activeTintForKind:item.controlKind] : UIColor.whiteColor;
        [btn setImage:[CC27ControlActions glyphImageForKind:item.controlKind active:active pointSize:(item.rect.cols >= 2 && item.rect.rows >= 2 ? 32.0 : 22.0)]
             forState:UIControlStateNormal];
        if (item.rect.cols >= 2) {
            [btn setTitle:[NSString stringWithFormat:@"  %@", [CC27ControlActions displayTitleForKind:item.controlKind]]
                 forState:UIControlStateNormal];
            btn.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        }
        __weak CC27SecondaryPageOverlayView *weakSelf = self;
        CC27ControlKind kind = item.controlKind;
        [btn addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            if (weakSelf.editing) return;
            [CC27ControlActions toggleControl:kind fromPresenter:weakSelf.presenter];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150000000ll), dispatch_get_main_queue(), ^{
                [weakSelf cc27_rebuildTiles];
            });
        }] forControlEvents:UIControlEventTouchUpInside];
        [tile addSubview:btn];

        if (self.editing && CC27CurrentSettings().editResizeEnabled) {
            // 27.3 CCUIEditingSettings pulsing 3.0pt edit border
            CALayer *border = [CALayer layer];
            border.frame = tile.bounds;
            border.cornerRadius = rad;
            border.cornerCurve = pill ? kCACornerCurveCircular : kCACornerCurveContinuous;
            border.borderWidth = kCC27EditPulsingBorderWidth;
            border.borderColor = [UIColor colorWithWhite:1.0 alpha:0.85].CGColor;
            CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
            pulse.fromValue = @(kCC27EditPulsingBorderMinAlpha);
            pulse.toValue = @(kCC27EditPulsingBorderMaxAlpha);
            pulse.duration = kCC27EditPulsingBorderPulseDuration;
            pulse.autoreverses = YES;
            pulse.repeatCount = HUGE_VALF;
            [border addAnimation:pulse forKey:@"cc27.editPulse"];
            [tile.layer addSublayer:border];

            // Curved bottom-right resize handle
            CC27ResizeHandleView *handle = [[CC27ResizeHandleView alloc] initWithFrame:CGRectMake(f.size.width - 34.0, f.size.height - 34.0, 34.0, 34.0)];
            NSString *tileId = item.identifier;
            CC27GridRect curRect = item.rect;
            handle.onResizeDelta = ^(CGPoint delta, BOOL ended) {
                if (!ended) return;
                uint8_t nextCols = (delta.x > 24.0) ? (curRect.cols < 2 ? 2 : 4) : ((delta.x < -24.0) ? 1 : curRect.cols);
                uint8_t nextRows = (delta.y > 24.0) ? 2 : ((delta.y < -24.0) ? 1 : curRect.rows);
                if (!CC27IsSupportedTileSize(nextCols, nextRows)) {
                    nextCols = (curRect.cols == 1) ? 2 : 1;
                    nextRows = 1;
                }
                if ([[CC27LayoutStore sharedStore] resizeTileWithIdentifier:tileId
                                                                     onPage:weakSelf.currentPageIndex
                                                                     toCols:nextCols
                                                                       rows:nextRows]) {
                    [weakSelf cc27_rebuildTiles];
                }
            };
            [tile addSubview:handle];
        }

        [self.scrollView addSubview:tile];
    }

    self.scrollView.contentSize = CGSizeMake(self.bounds.size.width, maxY + 48.0);
}

- (void)refreshAllGlass {
    for (CC27GlassSurfaceView *g in self.tileGlassViews) {
        [g refreshAppearanceAndPerformance];
    }
}

@end

// ============================================================================
// CC27GallerySheetView: 27.3 Controls Gallery Sheet (Gallery Glass Cards)
// ============================================================================

@interface CC27GallerySheetView ()
@property (nonatomic, strong) CC27GlassSurfaceView *sheetGlass;
@end

@implementation CC27GallerySheetView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.28];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissAnimated)];
        tap.cancelsTouchesInView = NO;
        [self addGestureRecognizer:tap];

        CGFloat h = MIN(frame.size.height * 0.56, 460.0);
        UIView *card = [[UIView alloc] initWithFrame:CGRectMake(14.0, frame.size.height - h - 20.0, frame.size.width - 28.0, h)];
        card.layer.cornerRadius = 32.0;
        card.layer.cornerCurve = kCACornerCurveContinuous;
        card.clipsToBounds = YES;
        [self addSubview:card];

        _sheetGlass = [[CC27GlassSurfaceView alloc] initWithStyle:CC27GlassStyleGallery shape:CC27GlassShapeSquircle];
        _sheetGlass.frame = card.bounds;
        [_sheetGlass applyCornerRadius:32.0 continuous:YES];
        [card addSubview:_sheetGlass];

        UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(20.0, 16.0, card.bounds.size.width - 40.0, 28.0)];
        title.text = @"添加 27.3 控制项";
        title.font = [UIFont systemFontOfSize:19.0 weight:UIFontWeightBold];
        title.textColor = UIColor.whiteColor;
        [card addSubview:title];

        UIScrollView *grid = [[UIScrollView alloc] initWithFrame:CGRectMake(16.0, 56.0, card.bounds.size.width - 32.0, h - 72.0)];
        [card addSubview:grid];

        CGFloat colW = (grid.bounds.size.width - 12.0) * 0.5;
        CGFloat rowH = 54.0;
        for (NSInteger k = CC27ControlKindWiFi; k <= CC27ControlKindPowerMenu; ++k) {
            NSInteger col = k % 2;
            NSInteger row = k / 2;
            UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
            b.frame = CGRectMake(col * (colW + 12.0), row * (rowH + 10.0), colW, rowH);
            b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
            b.layer.cornerRadius = 18.0;
            b.layer.cornerCurve = kCACornerCurveContinuous;
            b.tintColor = UIColor.whiteColor;
            [b setImage:[CC27ControlActions glyphImageForKind:(CC27ControlKind)k active:YES pointSize:18.0] forState:UIControlStateNormal];
            [b setTitle:[NSString stringWithFormat:@"  %@", [CC27ControlActions displayTitleForKind:(CC27ControlKind)k]] forState:UIControlStateNormal];
            b.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
            __weak CC27GallerySheetView *weakSelf = self;
            [b addAction:[UIAction actionWithHandler:^(__unused UIAction *a) {
                if (weakSelf.onSelectControl) weakSelf.onSelectControl((CC27ControlKind)k);
                [weakSelf dismissAnimated];
            }] forControlEvents:UIControlEventTouchUpInside];
            [grid addSubview:b];
        }
        grid.contentSize = CGSizeMake(grid.bounds.size.width, 5.0 * (rowH + 10.0) + 16.0);
    }
    return self;
}

- (void)presentAnimatedInView:(UIView *)parent {
    self.alpha = 0.0;
    [parent addSubview:self];
    [UIView animateWithDuration:kCC27ScrollResponse
                          delay:0.0
         usingSpringWithDamping:kCC27ScrollDamping
          initialSpringVelocity:0.0
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{ self.alpha = 1.0; }
                     completion:nil];
}

- (void)dismissAnimated {
    [UIView animateWithDuration:0.22 animations:^{
        self.alpha = 0.0;
    } completion:^(__unused BOOL finished) {
        [self removeFromSuperview];
        if (self.onDismiss) self.onDismiss();
    }];
}

@end
