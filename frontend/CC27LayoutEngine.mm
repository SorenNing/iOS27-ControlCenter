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
    // v0.1.1 expects 4 pages (Favorites / Media / Connectivity / Utilities)
    if ([saved isKindOfClass:NSArray.class] && saved.count >= 4) {
        for (NSDictionary *pd in saved) {
            if (![pd isKindOfClass:NSDictionary.class]) continue;
            CC27PageModel *page = [CC27PageModel new];
            page.title = [pd[@"title"] isKindOfClass:NSString.class] ? pd[@"title"] : @"页面";
            page.symbolName = [pd[@"symbol"] isKindOfClass:NSString.class] ? pd[@"symbol"] : @"circle.grid.2x2";
            page.pageKind = (CC27PageKind)[pd[@"pageKind"] integerValue];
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
        if (self.mutablePages.count >= 4) return;
    }
    [self buildDefaultPages];
}

- (void)buildDefaultPages {
    [self.mutablePages removeAllObjects];

    // Page 0: Favorites (hosts system iOS 17 CC modules wrapped in 27.3 Liquid Glass)
    CC27PageModel *fav = [CC27PageModel new];
    fav.title = @"常用";
    fav.symbolName = @"heart.fill";
    fav.pageKind = CC27PageKindFavorites;
    fav.tiles = [NSMutableArray array];
    [self.mutablePages addObject:fav];

    // Page 1: Media (dedicated 27.3 Now Playing page)
    CC27PageModel *media = [CC27PageModel new];
    media.title = @"媒体";
    media.symbolName = @"play.fill";
    media.pageKind = CC27PageKindMedia;
    media.tiles = [NSMutableArray array];
    [self.mutablePages addObject:media];

    // Page 2: Connectivity (full 27.3 independent wireless controls)
    CC27PageModel *conn = [CC27PageModel new];
    conn.title = @"连接";
    conn.symbolName = @"antenna.radiowaves.left.and.right";
    conn.pageKind = CC27PageKindGrid;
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

    // Page 3: Utilities & Quick Launchers
    CC27PageModel *util = [CC27PageModel new];
    util.title = @"快捷";
    util.symbolName = @"slider.horizontal.3";
    util.pageKind = CC27PageKindGrid;
    util.tiles = [NSMutableArray array];
    const struct { const char *ident; CC27ControlKind kind; CC27GridRect r; } utilDefaults[] = {
        { "cc27.lowpower",    CC27ControlKindLowPower,        {0, 0, 2, 1} },
        { "cc27.darkmode",    CC27ControlKindDarkMode,        {2, 0, 2, 1} },
        { "cc27.orientation", CC27ControlKindOrientationLock, {0, 1, 2, 1} },
        { "cc27.lock",        CC27ControlKindLockScreen,      {2, 1, 2, 1} },
        { "cc27.camera",      CC27ControlKindCamera,          {0, 2, 1, 1} },
        { "cc27.calculator",  CC27ControlKindCalculator,      {1, 2, 1, 1} },
        { "cc27.timer",       CC27ControlKindTimer,           {2, 2, 1, 1} },
        { "cc27.settings",    CC27ControlKindSettings,        {3, 2, 1, 1} },
        { "cc27.power",       CC27ControlKindPowerMenu,       {0, 3, 4, 2} },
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
    if (page.pageKind != CC27PageKindGrid) return NO;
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
            @"pageKind": @(p.pageKind),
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
        _addButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _addButton.tintColor = UIColor.whiteColor;
        [_addButton setImage:[UIImage systemImageNamed:@"plus"] forState:UIControlStateNormal];
        [_addButton insertSubview:_addGlass atIndex:0];
        [_addButton addTarget:self action:@selector(cc27_addTapped) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_addButton];

        _powerGlass = [[CC27GlassSurfaceView alloc] initWithStyle:CC27GlassStyleFrost shape:CC27GlassShapeCircle];
        _powerButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _powerButton.tintColor = UIColor.whiteColor;
        [_powerButton setImage:[CC27ControlActions glyphImageForKind:CC27ControlKindPowerMenu active:NO pointSize:16.0]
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
    CGFloat btnSize = 34.0;
    CGFloat y = MAX((self.bounds.size.height - btnSize) * 0.5, 0.0);
    self.addButton.frame = CGRectMake(24.0, y, btnSize, btnSize);
    self.addGlass.frame = self.addButton.bounds;
    self.powerButton.frame = CGRectMake(self.bounds.size.width - 24.0 - btnSize, y, btnSize, btnSize);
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
        [self addSubview:_railGlass];
    }
    return self;
}

- (void)configureWithPages:(NSArray<CC27PageModel *> *)pages {
    for (UIButton *b in self.pageButtons) [b removeFromSuperview];
    [self.pageButtons removeAllObjects];

    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:12.0
                                                                                      weight:UIImageSymbolWeightSemibold];
    for (NSUInteger i = 0; i < pages.count; ++i) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.tag = (NSInteger)i;
        UIImage *img = [UIImage systemImageNamed:pages[i].symbolName withConfiguration:cfg];
        [b setImage:img forState:UIControlStateNormal];
        b.tintColor = (i == self.selectedPageIndex) ? UIColor.whiteColor : [UIColor colorWithWhite:1.0 alpha:0.42];
        [b addTarget:self action:@selector(cc27_pageTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:b];
        [self.pageButtons addObject:b];
    }
    [self setNeedsLayout];
}

- (void)setSelectedPageIndex:(NSUInteger)selectedPageIndex {
    _selectedPageIndex = selectedPageIndex;
    for (NSUInteger i = 0; i < self.pageButtons.count; ++i) {
        self.pageButtons[i].tintColor = (i == selectedPageIndex) ? UIColor.whiteColor : [UIColor colorWithWhite:1.0 alpha:0.42];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.railGlass.frame = self.bounds;
    CGFloat itemH = 28.0;
    CGFloat startY = MAX((self.bounds.size.height - itemH * self.pageButtons.count) * 0.5, 4.0);
    for (NSUInteger i = 0; i < self.pageButtons.count; ++i) {
        self.pageButtons[i].frame = CGRectMake(0.0, startY + i * itemH, self.bounds.size.width, itemH);
    }
}

- (void)refreshGlass {
    [self.railGlass refreshAppearanceAndPerformance];
}

- (void)cc27_pageTapped:(UIButton *)sender {
    NSUInteger idx = (NSUInteger)sender.tag;
    self.selectedPageIndex = idx;
    UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [g impactOccurred];
    if (self.onSelectPage) self.onSelectPage(idx);
}

@end

// ============================================================================
// CC27ResizeHandleView: 27.3 Curved Bottom-Right Arc Handle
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
        _arcLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.92].CGColor;
        _arcLayer.lineWidth = 4.5;
        _arcLayer.lineCap = kCALineCapRound;
        [self.layer addSublayer:_arcLayer];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(cc27_panned:)];
        [self addGestureRecognizer:pan];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    CGPoint center = CGPointMake(CGRectGetMidX(b) - 4.0, CGRectGetMidY(b) - 4.0);
    CGFloat radius = MIN(b.size.width, b.size.height) * 0.42;
    UIBezierPath *path = [UIBezierPath bezierPathWithArcCenter:center
                                                        radius:radius
                                                    startAngle:0.15
                                                      endAngle:M_PI_2 - 0.15
                                                     clockwise:YES];
    self.arcLayer.path = path.CGPath;
}

- (void)cc27_panned:(UIPanGestureRecognizer *)pan {
    CGPoint t = [pan translationInView:self.superview];
    BOOL ended = (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled);
    if (ended) {
        UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [g impactOccurredWithIntensity:kCC27ResizeHapticIntensity];
    }
    if (self.onResizeDelta) self.onResizeDelta(t, ended);
}

@end

// ============================================================================
// CC27SecondaryPageOverlayView: Full-Page 27.3 Media / Connectivity / Utilities
// ============================================================================

@interface CC27SecondaryPageOverlayView ()
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) NSMutableArray<CC27GlassSurfaceView *> *tileGlassViews;
@property (nonatomic, strong, nullable) CC27PageModel *currentPage;
@property (nonatomic, assign) NSUInteger currentPageIndex;
@property (nonatomic, strong, nullable) UILabel *mediaTitleLabel;
@property (nonatomic, strong, nullable) UILabel *mediaArtistLabel;
@property (nonatomic, strong, nullable) UIImageView *mediaArtView;
@property (nonatomic, strong, nullable) UIButton *mediaPlayBtn;
@end

@implementation CC27SecondaryPageOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        _tileGlassViews = [NSMutableArray array];
        _scrollView = [[UIScrollView alloc] initWithFrame:frame];
        _scrollView.showsVerticalScrollIndicator = NO;
        _scrollView.alwaysBounceVertical = YES;
        [self addSubview:_scrollView];

        // Support vertical swipe to move cleanly between 27.3 pages
        UISwipeGestureRecognizer *swipeUp = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(cc27_swipedUp)];
        swipeUp.direction = UISwipeGestureRecognizerDirectionUp;
        [self addGestureRecognizer:swipeUp];

        UISwipeGestureRecognizer *swipeDown = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(cc27_swipedDown)];
        swipeDown.direction = UISwipeGestureRecognizerDirectionDown;
        [self addGestureRecognizer:swipeDown];
    }
    return self;
}

- (void)cc27_swipedUp {
    if (self.onRequestPageStep) self.onRequestPageStep(1);
}

- (void)cc27_swipedDown {
    if (self.onRequestPageStep) self.onRequestPageStep(-1);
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

- (void)cc27_buildMediaPage {
    CGFloat sidePad = 24.0;
    CGFloat cardW = MAX(self.bounds.size.width - sidePad * 2.0 - 26.0, 220.0);
    CGFloat cardH = MIN(self.bounds.size.height - 60.0, 390.0);
    CGRect cardRect = CGRectMake(sidePad, 16.0, cardW, cardH);

    UIView *card = [[UIView alloc] initWithFrame:cardRect];
    CC27GlassSurfaceView *glass = [[CC27GlassSurfaceView alloc] initWithStyle:CC27CurrentSettings().glassStyle shape:CC27GlassShapeSquircle];
    glass.frame = card.bounds;
    [glass applyCornerRadius:34.0 continuous:YES];
    [card addSubview:glass];
    [self.tileGlassViews addObject:glass];

    CGFloat artSize = MIN(cardW - 56.0, 180.0);
    UIImageView *art = [[UIImageView alloc] initWithFrame:CGRectMake((cardW - artSize) * 0.5, 28.0, artSize, artSize)];
    art.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    art.contentMode = UIViewContentModeScaleAspectFill;
    art.layer.cornerRadius = 22.0;
    art.layer.cornerCurve = kCACornerCurveContinuous;
    art.clipsToBounds = YES;
    art.tintColor = [UIColor colorWithWhite:1.0 alpha:0.65];
    art.image = [UIImage systemImageNamed:@"music.note"];
    [card addSubview:art];
    self.mediaArtView = art;

    UILabel *titleLbl = [[UILabel alloc] initWithFrame:CGRectMake(24.0, CGRectGetMaxY(art.frame) + 18.0, cardW - 48.0, 26.0)];
    titleLbl.text = @"正在读取媒体…";
    titleLbl.textAlignment = NSTextAlignmentCenter;
    titleLbl.textColor = UIColor.whiteColor;
    titleLbl.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightBold];
    [card addSubview:titleLbl];
    self.mediaTitleLabel = titleLbl;

    UILabel *artistLbl = [[UILabel alloc] initWithFrame:CGRectMake(24.0, CGRectGetMaxY(titleLbl.frame) + 4.0, cardW - 48.0, 20.0)];
    artistLbl.text = @"";
    artistLbl.textAlignment = NSTextAlignmentCenter;
    artistLbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.72];
    artistLbl.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    [card addSubview:artistLbl];
    self.mediaArtistLabel = artistLbl;

    CGFloat btnY = CGRectGetMaxY(artistLbl.frame) + 22.0;
    CGFloat btnW = 54.0;
    CGFloat midX = cardW * 0.5;
    UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:24.0 weight:UIImageSymbolWeightBold];

    UIButton *prevBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    prevBtn.frame = CGRectMake(midX - btnW * 1.8, btnY, btnW, btnW);
    prevBtn.tintColor = UIColor.whiteColor;
    [prevBtn setImage:[UIImage systemImageNamed:@"backward.fill" withConfiguration:symCfg] forState:UIControlStateNormal];
    __weak CC27SecondaryPageOverlayView *weakSelf = self;
    [prevBtn addAction:[UIAction actionWithHandler:^(__unused UIAction *a) {
        [CC27ControlActions sendMediaCommand:CC27MediaCommandPreviousTrack];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250000000ll), dispatch_get_main_queue(), ^{ [weakSelf cc27_refreshMediaInfo]; });
    }] forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:prevBtn];

    UIButton *playBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    playBtn.frame = CGRectMake(midX - btnW * 0.5, btnY, btnW, btnW);
    playBtn.tintColor = UIColor.whiteColor;
    [playBtn setImage:[UIImage systemImageNamed:@"play.fill" withConfiguration:symCfg] forState:UIControlStateNormal];
    [playBtn addAction:[UIAction actionWithHandler:^(__unused UIAction *a) {
        [CC27ControlActions sendMediaCommand:CC27MediaCommandTogglePlayPause];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250000000ll), dispatch_get_main_queue(), ^{ [weakSelf cc27_refreshMediaInfo]; });
    }] forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:playBtn];
    self.mediaPlayBtn = playBtn;

    UIButton *nextBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    nextBtn.frame = CGRectMake(midX + btnW * 0.8, btnY, btnW, btnW);
    nextBtn.tintColor = UIColor.whiteColor;
    [nextBtn setImage:[UIImage systemImageNamed:@"forward.fill" withConfiguration:symCfg] forState:UIControlStateNormal];
    [nextBtn addAction:[UIAction actionWithHandler:^(__unused UIAction *a) {
        [CC27ControlActions sendMediaCommand:CC27MediaCommandNextTrack];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250000000ll), dispatch_get_main_queue(), ^{ [weakSelf cc27_refreshMediaInfo]; });
    }] forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:nextBtn];

    [self.scrollView addSubview:card];
    self.scrollView.contentSize = CGSizeMake(self.bounds.size.width, CGRectGetMaxY(cardRect) + 40.0);
    [self cc27_refreshMediaInfo];
}

- (void)cc27_refreshMediaInfo {
    __weak CC27SecondaryPageOverlayView *weakSelf = self;
    [CC27ControlActions fetchNowPlayingWithCompletion:^(CC27NowPlayingInfo *info) {
        CC27SecondaryPageOverlayView *s = weakSelf;
        if (!s) return;
        s.mediaTitleLabel.text = info.title;
        s.mediaArtistLabel.text = info.artist;
        if (info.artwork) {
            s.mediaArtView.image = info.artwork;
            s.mediaArtView.contentMode = UIViewContentModeScaleAspectFill;
        } else {
            s.mediaArtView.image = [UIImage systemImageNamed:@"music.note"];
            s.mediaArtView.contentMode = UIViewContentModeCenter;
        }
        UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:24.0 weight:UIImageSymbolWeightBold];
        [s.mediaPlayBtn setImage:[UIImage systemImageNamed:(info.playing ? @"pause.fill" : @"play.fill") withConfiguration:symCfg]
                        forState:UIControlStateNormal];
    }];
}

- (void)cc27_rebuildTiles {
    for (UIView *v in [self.scrollView.subviews copy]) [v removeFromSuperview];
    [self.tileGlassViews removeAllObjects];
    if (!self.currentPage || CGRectIsEmpty(self.bounds)) return;

    if (self.currentPage.pageKind == CC27PageKindMedia) {
        [self cc27_buildMediaPage];
        return;
    }

    CGFloat sidePad = 24.0;
    CGFloat gap = 14.0;
    CGFloat availW = MAX(self.bounds.size.width - sidePad * 2.0 - 26.0, 200.0);
    CGFloat cell = floor((availW - gap * (CC27_GRID_COLUMNS - 1)) / (CGFloat)CC27_GRID_COLUMNS);
    CGFloat maxY = 0.0;

    for (CC27GridTileItem *item in self.currentPage.tiles) {
        CGRect f = CGRectMake(
            sidePad + item.rect.col * (cell + gap),
            16.0 + item.rect.row * (cell + gap),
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
        [glass applyCornerRadius:rad continuous:!pill];
        [tile addSubview:glass];
        [self.tileGlassViews addObject:glass];

        BOOL active = [CC27ControlActions isControlActive:item.controlKind];
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.frame = tile.bounds;
        btn.tintColor = active ? [CC27ControlActions activeTintForKind:item.controlKind] : UIColor.whiteColor;
        [btn setImage:[CC27ControlActions glyphImageForKind:item.controlKind active:active pointSize:(item.rect.cols >= 2 && item.rect.rows >= 2 ? 30.0 : 21.0)]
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
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180000000ll), dispatch_get_main_queue(), ^{
                [weakSelf cc27_rebuildTiles];
            });
        }] forControlEvents:UIControlEventTouchUpInside];
        [tile addSubview:btn];

        if (self.editing && CC27CurrentSettings().editResizeEnabled) {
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

            // Top-left '-' remove badge
            UIButton *delBtn = [UIButton buttonWithType:UIButtonTypeSystem];
            delBtn.frame = CGRectMake(-4.0, -4.0, 24.0, 24.0);
            delBtn.backgroundColor = [UIColor colorWithWhite:0.92 alpha:0.90];
            delBtn.tintColor = UIColor.darkGrayColor;
            delBtn.layer.cornerRadius = 12.0;
            [delBtn setImage:[UIImage systemImageNamed:@"minus"] forState:UIControlStateNormal];
            NSString *tileId = item.identifier;
            [delBtn addAction:[UIAction actionWithHandler:^(__unused UIAction *a) {
                [[CC27LayoutStore sharedStore] removeTileWithIdentifier:tileId onPage:weakSelf.currentPageIndex];
                [weakSelf cc27_rebuildTiles];
            }] forControlEvents:UIControlEventTouchUpInside];
            [tile addSubview:delBtn];

            // Curved bottom-right resize handle
            CC27ResizeHandleView *handle = [[CC27ResizeHandleView alloc] initWithFrame:CGRectMake(f.size.width - 34.0, f.size.height - 34.0, 34.0, 34.0)];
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

    if (self.editing) {
        UIButton *addMore = [UIButton buttonWithType:UIButtonTypeSystem];
        addMore.frame = CGRectMake((self.bounds.size.width - 170.0) * 0.5, maxY + 24.0, 170.0, 44.0);
        addMore.tintColor = UIColor.whiteColor;
        [addMore setImage:[UIImage systemImageNamed:@"plus.circle.fill"] forState:UIControlStateNormal];
        [addMore setTitle:@"  添加控制项" forState:UIControlStateNormal];
        addMore.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
        CC27GlassSurfaceView *btnGlass = [[CC27GlassSurfaceView alloc] initWithStyle:CC27GlassStyleGallery shape:CC27GlassShapeCapsule];
        btnGlass.frame = addMore.bounds;
        [addMore insertSubview:btnGlass atIndex:0];
        [self.tileGlassViews addObject:btnGlass];
        __weak CC27SecondaryPageOverlayView *weakSelf = self;
        [addMore addAction:[UIAction actionWithHandler:^(__unused UIAction *a) {
            if (weakSelf.onRequestOpenGallery) weakSelf.onRequestOpenGallery();
        }] forControlEvents:UIControlEventTouchUpInside];
        [self.scrollView addSubview:addMore];
        maxY = CGRectGetMaxY(addMore.frame);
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
        self.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.32];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissAnimated)];
        tap.cancelsTouchesInView = NO;
        [self addGestureRecognizer:tap];

        CGFloat h = MIN(frame.size.height * 0.60, 500.0);
        UIView *card = [[UIView alloc] initWithFrame:CGRectMake(14.0, frame.size.height - h - 22.0, frame.size.width - 28.0, h)];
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
        CGFloat rowH = 50.0;
        NSInteger rows = (CC27ControlKindCount + 1) / 2;
        for (NSInteger k = 0; k < CC27ControlKindCount; ++k) {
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
        grid.contentSize = CGSizeMake(grid.bounds.size.width, rows * (rowH + 10.0) + 16.0);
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
