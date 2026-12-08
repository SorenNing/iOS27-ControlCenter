#import "CC27ShellViewController.h"
#import "CC27Assets.h"
#import "CC27Preferences.h"
#import "CC27ModuleCatalog.h"
#import "CC27ModuleHost.h"
#import "CC27LayoutPersistence.h"
#import "CC27TileView.h"
#import "CC27PageRailView.h"
#import "CC27GalleryViewController.h"
#include "../common/CC27Metrics.h"
#include "../common/CC27GridModel.h"
#import <objc/message.h>

// Forward declarations
static CGRect CC27FrameForGridRect(cc27::GridRect r, CGFloat originX, CGFloat originY, CGFloat cellSize, CGFloat spacing);
static void CC27ResetLayoutDarwinNotify(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo);

static CGRect CC27FrameForGridRect(cc27::GridRect r, CGFloat originX, CGFloat originY, CGFloat cellSize, CGFloat spacing) {
    CGFloat x = originX + r.col * (cellSize + spacing);
    CGFloat y = originY + r.row * (cellSize + spacing);
    CGFloat w = r.cols * cellSize + (r.cols - 1) * spacing;
    CGFloat h = r.rows * cellSize + (r.rows - 1) * spacing;
    return CGRectMake(x, y, w, h);
}

static void CC27ResetLayoutDarwinNotify(CFNotificationCenterRef center,
                                        void *observer,
                                        CFStringRef name,
                                        const void *object,
                                        CFDictionaryRef userInfo) {
    (void)center; (void)name; (void)object; (void)userInfo;
    CC27ShellViewController *shell = (__bridge CC27ShellViewController *)observer;
    dispatch_async(dispatch_get_main_queue(), ^{
        [shell resetToDefaultLayout];
    });
}

// ============================================================================
// CC27PageCanvasView — Single 4x8 Page with 27.3 Pulsing Empty Grid Cells
// ============================================================================

@interface CC27PageCanvasView : UIView
@property (nonatomic, assign) NSUInteger pageIndex;
@property (nonatomic, strong) NSMutableArray<UIView *> *emptyGridCells;
@property (nonatomic, strong) NSMutableDictionary<NSString *, CC27TileView *> *tileViewsByUid;
@property (nonatomic, assign) CGFloat gridOriginX;
@property (nonatomic, assign) CGFloat gridOriginY;
@property (nonatomic, assign) CGFloat cellSize;
@property (nonatomic, assign) BOOL showingEmptyCells;
- (void)updateGridMetricsOriginX:(CGFloat)ox originY:(CGFloat)oy cellSize:(CGFloat)cell;
- (void)setEmptyCellsVisible:(BOOL)visible occupiedTiles:(const std::vector<cc27::TileRecord> &)tiles;
@end

@implementation CC27PageCanvasView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        _tileViewsByUid = [NSMutableDictionary dictionary];
        _emptyGridCells = [NSMutableArray arrayWithCapacity:kCC27GridCols * kCC27GridRows];

        for (uint8_t r = 0; r < kCC27GridRows; ++r) {
            for (uint8_t c = 0; c < kCC27GridCols; ++c) {
                UIView *cell = [[UIView alloc] initWithFrame:CGRectZero];
                cell.backgroundColor = UIColor.clearColor;
                cell.layer.borderWidth = kCC27EditingPulsingBorderWidth;
                cell.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:kCC27EditingPulsingMaxAlpha].CGColor;
                cell.userInteractionEnabled = NO;
                cell.alpha = 0.0;
                [self addSubview:cell];
                [_emptyGridCells addObject:cell];
            }
        }
    }
    return self;
}

- (void)updateGridMetricsOriginX:(CGFloat)ox originY:(CGFloat)oy cellSize:(CGFloat)cell {
    self.gridOriginX = ox;
    self.gridOriginY = oy;
    self.cellSize = cell;

    for (uint8_t r = 0; r < kCC27GridRows; ++r) {
        for (uint8_t c = 0; c < kCC27GridCols; ++c) {
            NSUInteger idx = (NSUInteger)r * kCC27GridCols + c;
            UIView *v = self.emptyGridCells[idx];
            CGRect f = CC27FrameForGridRect({ c, r, 1, 1 }, ox, oy, cell, kCC27GridSpacing);
            v.frame = f;
            v.layer.cornerRadius = cell * 0.5;
        }
    }
}

- (void)setEmptyCellsVisible:(BOOL)visible occupiedTiles:(const std::vector<cc27::TileRecord> &)tiles {
    self.showingEmptyCells = visible;
    bool occ[kCC27GridCols * kCC27GridRows] = {};
    for (const auto &t : tiles) {
        for (uint8_t r = t.rect.row; r < t.rect.row + t.rect.rows && r < kCC27GridRows; ++r) {
            for (uint8_t c = t.rect.col; c < t.rect.col + t.rect.cols && c < kCC27GridCols; ++c) {
                occ[r * kCC27GridCols + c] = true;
            }
        }
    }

    for (NSUInteger idx = 0; idx < self.emptyGridCells.count; ++idx) {
        UIView *cell = self.emptyGridCells[idx];
        [cell.layer removeAnimationForKey:@"cc27.pulse"];
        BOOL show = visible && !occ[idx];
        if (show) {
            cell.alpha = kCC27EditingPulsingMaxAlpha;
            CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
            pulse.fromValue = @(kCC27EditingPulsingMinAlpha);
            pulse.toValue = @(kCC27EditingPulsingMaxAlpha);
            pulse.duration = kCC27EditingPulsingDuration;
            pulse.autoreverses = YES;
            pulse.repeatCount = HUGE_VALF;
            pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
            [cell.layer addAnimation:pulse forKey:@"cc27.pulse"];
        } else {
            cell.alpha = 0.0;
        }
    }
}

@end

// ============================================================================
// CC27ShellViewController
// ============================================================================

@interface CC27ShellViewController () <UIScrollViewDelegate, UIGestureRecognizerDelegate, CC27TileViewDelegate> {
    std::vector<cc27::PageRecord> _pages;
    std::vector<cc27::TileRecord> _resizeSnapshotTiles;
    cc27::GridSize _resizeStartSize;
    cc27::GridSize _resizeCurrentSnappedSize;
}
@property (nonatomic, strong) UIScrollView *pagingScrollView;
@property (nonatomic, strong) NSMutableArray<CC27PageCanvasView *> *pageViews;
@property (nonatomic, strong) CC27PageRailView *pageRailView;

// Top 27.3 Header Chrome ('+' edit toggle + long-press Power button)
@property (nonatomic, strong) UIButton *addEditButton;
@property (nonatomic, strong) UIButton *powerButton;
@property (nonatomic, strong) UILabel *powerHintPill;

// Bottom Edit-Mode '+ 添加控制项' Pill
@property (nonatomic, strong) UIButton *addControlPill;

// Drag-to-Reorder Overlay State
@property (nonatomic, strong) UIView *dragOverlayView;
@property (nonatomic, strong, nullable) CC27TileView *activeDragTile;
@property (nonatomic, assign) NSUInteger dragOriginPageIndex;
@property (nonatomic, assign) NSUInteger dragCurrentPageIndex;
@property (nonatomic, assign) CGPoint dragTouchOffset;
@property (nonatomic, strong, nullable) NSTimer *edgePageTimer;
@property (nonatomic, assign) NSInteger pendingEdgeDirection;

// Resize State
@property (nonatomic, weak, nullable) CC27TileView *activeResizeTile;
@property (nonatomic, assign) NSUInteger activeResizePageIndex;

@property (nonatomic, assign) NSUInteger currentPageIndex;
@property (nonatomic, assign) CGFloat cachedCellSize;
@property (nonatomic, assign) CGFloat cachedOriginX;
@property (nonatomic, assign) CGFloat cachedOriginY;
@property (nonatomic, assign) BOOL nativeModuleExpanded;
@end

@implementation CC27ShellViewController

- (instancetype)init {
    self = [super init];
    if (self) {
        _pageViews = [NSMutableArray array];
        _pages = [CC27LayoutPersistence loadPagesOrDefault];
        _headerSafeTopY = 128.0;
    }
    return self;
}

- (void)dealloc {
    [self.edgePageTimer invalidate];
    CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), (__bridge const void *)self);
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

// Native CCUIModuleCollectionViewController still drives appearance/active transitions for adopted
// CCUIContentModuleContainerViewControllers; disable automatic forwarding to prevent double callbacks.
- (BOOL)shouldAutomaticallyForwardAppearanceMethods {
    return NO;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;

    // 1. Fluid Vertical Paging ScrollView (iOS 27.3 Multi-Page Container)
    self.pagingScrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    self.pagingScrollView.pagingEnabled = YES;
    self.pagingScrollView.showsVerticalScrollIndicator = NO;
    self.pagingScrollView.showsHorizontalScrollIndicator = NO;
    self.pagingScrollView.alwaysBounceVertical = YES;
    self.pagingScrollView.clipsToBounds = NO;
    self.pagingScrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.pagingScrollView.delegate = self;
    [self.view addSubview:self.pagingScrollView];

    // Blank-area tap (dismiss CC outside edit mode, exit edit mode inside edit mode)
    UITapGestureRecognizer *blankTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(cc27_handleBlankTap:)];
    blankTap.cancelsTouchesInView = NO;
    blankTap.delegate = self;
    [self.pagingScrollView addGestureRecognizer:blankTap];

    // Blank-area long-press to enter 27.3 editing mode on ANY page (including ❤️ Page 0!)
    UILongPressGestureRecognizer *blankLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(cc27_handleBlankLongPress:)];
    blankLongPress.minimumPressDuration = 0.45;
    blankLongPress.cancelsTouchesInView = NO;
    blankLongPress.delegate = self;
    [self.pagingScrollView addGestureRecognizer:blankLongPress];

    // 2. Right-Edge Vertical Page Indicator Rail
    self.pageRailView = [[CC27PageRailView alloc] initWithFrame:CGRectZero];
    __weak __typeof__(self) weakSelf = self;
    self.pageRailView.onSelectPageIndex = ^(NSUInteger idx) {
        [weakSelf scrollToPageIndex:idx animated:YES];
    };
    [self.view addSubview:self.pageRailView];

    // 3. Top Header Bar Buttons ('+' and Power) — Pure Native Material Platter
    self.addEditButton = [self createHeaderCircleButtonWithSymbol:@"plus"];
    [self.addEditButton addTarget:self action:@selector(cc27_addEditTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.addEditButton];

    self.powerButton = [self createHeaderCircleButtonWithSymbol:@"power"];
    [self.powerButton addTarget:self action:@selector(cc27_powerTapped) forControlEvents:UIControlEventTouchUpInside];
    UILongPressGestureRecognizer *powerLP = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(cc27_powerLongPressed:)];
    powerLP.minimumPressDuration = 0.45;
    [self.powerButton addGestureRecognizer:powerLP];
    [self.view addSubview:self.powerButton];

    self.powerHintPill = [[UILabel alloc] initWithFrame:CGRectZero];
    self.powerHintPill.text = @"  长按以关机  ";
    self.powerHintPill.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
    self.powerHintPill.textColor = UIColor.whiteColor;
    self.powerHintPill.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.78];
    self.powerHintPill.layer.cornerRadius = 13.0;
    self.powerHintPill.clipsToBounds = YES;
    self.powerHintPill.alpha = 0.0;
    [self.view addSubview:self.powerHintPill];

    // 4. Bottom '+ 添加控制项' Pill (Visible in Edit Mode)
    self.addControlPill = [UIButton buttonWithType:UIButtonTypeSystem];
    UIView *pillMat = CC27CreateNativePlatterView();
    pillMat.frame = CGRectZero;
    pillMat.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.addControlPill insertSubview:pillMat atIndex:0];
    self.addControlPill.layer.cornerRadius = 22.0;
    self.addControlPill.layer.cornerCurve = kCACornerCurveContinuous;
    self.addControlPill.clipsToBounds = YES;
    self.addControlPill.tintColor = UIColor.whiteColor;
    [self.addControlPill setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.addControlPill.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
    [self.addControlPill setImage:CC27LoadIconImage(@"plus.circle.fill", nil, 16.0, UIImageSymbolWeightSemibold)
                         forState:UIControlStateNormal];
    [self.addControlPill setTitle:@"  添加控制项" forState:UIControlStateNormal];
    [self.addControlPill addTarget:self action:@selector(cc27_openGalleryTapped) forControlEvents:UIControlEventTouchUpInside];
    self.addControlPill.alpha = 0.0;
    self.addControlPill.hidden = YES;
    [self.view addSubview:self.addControlPill];

    // 5. Drag Overlay Container (Floats dragged tile cleanly above all pages)
    self.dragOverlayView = [[UIView alloc] initWithFrame:self.view.bounds];
    self.dragOverlayView.userInteractionEnabled = NO;
    self.dragOverlayView.backgroundColor = UIColor.clearColor;
    self.dragOverlayView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.dragOverlayView];

    // Wire host callbacks & Darwin notifications
    CC27ModuleHost.sharedHost.onModuleExpandedStateChanged = ^(BOOL expanded) {
        [weakSelf handleNativeModuleExpanded:expanded];
    };
    CC27ModuleHost.sharedHost.onSystemModulesReloaded = ^{
        [weakSelf refreshAllPagesAndModules];
    };

    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge const void *)self,
        &CC27ResetLayoutDarwinNotify,
        CFSTR(CC27_NOTIFY_RESET_LAYOUT),
        nullptr,
        CFNotificationSuspensionBehaviorDeliverImmediately);

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(syncPreferencesAndChrome)
                                               name:@CC27_NOTIFY_PREFS_CHANGED
                                             object:nil];

    [self rebuildAllPageViews];
    [self syncPreferencesAndChrome];
}

- (UIButton *)createHeaderCircleButtonWithSymbol:(NSString *)symbol {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    UIView *mat = CC27CreateNativePlatterView();
    mat.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [btn insertSubview:mat atIndex:0];
    btn.layer.cornerRadius = 18.0;
    btn.clipsToBounds = YES;
    btn.tintColor = UIColor.whiteColor;
    [btn setImage:CC27LoadIconImage(symbol, nil, 16.0, UIImageSymbolWeightSemibold) forState:UIControlStateNormal];
    return btn;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    if (CGRectIsEmpty(b)) return;

    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat headerY = MAX(self.headerSafeTopY, MAX(safe.top + 48.0, 96.0));
    CGFloat btnSize = 36.0;
    self.addEditButton.frame = CGRectMake(kCC27GridSideMargin, headerY, btnSize, btnSize);
    self.powerButton.frame = CGRectMake(b.size.width - kCC27GridSideMargin - btnSize, headerY, btnSize, btnSize);
    [self.powerHintPill sizeToFit];
    CGFloat hintW = self.powerHintPill.bounds.size.width + 8.0;
    self.powerHintPill.frame = CGRectMake(CGRectGetMinX(self.powerButton.frame) - hintW - 8.0,
                                          headerY + 5.0, hintW, 26.0);

    CGFloat gridTopInset = headerY + btnSize + 14.0;
    CGFloat gridBottomInset = MAX(safe.bottom, 24.0) + 56.0;
    self.cachedCellSize = (CGFloat)CC27ComputeCellSize(b.size.width, b.size.height, gridTopInset, gridBottomInset);

    CGFloat totalGridW = kCC27GridCols * self.cachedCellSize + (kCC27GridCols - 1) * kCC27GridSpacing;
    self.cachedOriginX = floor((b.size.width - kCC27GridRightRailReserve - totalGridW + 10.0) * 0.5);
    if (self.cachedOriginX < 16.0) self.cachedOriginX = 16.0;
    self.cachedOriginY = gridTopInset;

    self.pagingScrollView.frame = b;
    self.pagingScrollView.contentSize = CGSizeMake(b.size.width, b.size.height * MAX((NSUInteger)1, (NSUInteger)_pages.size()));

    for (NSUInteger i = 0; i < self.pageViews.count && i < _pages.size(); ++i) {
        CC27PageCanvasView *pv = self.pageViews[i];
        pv.frame = CGRectMake(0.0, i * b.size.height, b.size.width, b.size.height);
        [pv updateGridMetricsOriginX:self.cachedOriginX originY:self.cachedOriginY cellSize:self.cachedCellSize];
        for (const auto &tileRec : _pages[i].tiles) {
            NSString *uid = [NSString stringWithUTF8String:tileRec.uid.c_str()];
            CC27TileView *tv = pv.tileViewsByUid[uid];
            if (tv && tv != self.activeDragTile && tv != self.activeResizeTile) {
                tv.frame = CC27FrameForGridRect(tileRec.rect, self.cachedOriginX, self.cachedOriginY, self.cachedCellSize, kCC27GridSpacing);
                [tv applyGridRect:tileRec.rect animated:NO];
            }
        }
        [pv setEmptyCellsVisible:self.editingMode occupiedTiles:_pages[i].tiles];
    }

    // Keep current page aligned after layout changes
    if (!self.pagingScrollView.isDragging && !self.pagingScrollView.isDecelerating && self.currentPageIndex < _pages.size()) {
        CGFloat targetY = self.currentPageIndex * b.size.height;
        if (fabs(self.pagingScrollView.contentOffset.y - targetY) > 1.0) {
            self.pagingScrollView.contentOffset = CGPointMake(0.0, targetY);
        }
    }

    // Right-Edge Page Rail centered vertically in grid area
    CGFloat railH = MAX(48.0, (CGFloat)_pages.size() * 30.0 + 16.0);
    CGFloat railW = 28.0;
    CGFloat railCenterY = gridTopInset + (b.size.height - gridTopInset - gridBottomInset) * 0.42;
    self.pageRailView.frame = CGRectMake(b.size.width - railW - 6.0, railCenterY - railH * 0.5, railW, railH);

    // Bottom '+ 添加控制项' Pill
    CGFloat pillW = 166.0;
    CGFloat pillH = 44.0;
    self.addControlPill.frame = CGRectMake((b.size.width - pillW) * 0.5,
                                           b.size.height - MAX(safe.bottom, 18.0) - pillH - 6.0,
                                           pillW, pillH);
}

#pragma mark - Rebuild & Module Sync

- (void)rebuildAllPageViews {
    for (CC27PageCanvasView *pv in self.pageViews) {
        for (CC27TileView *tv in pv.tileViewsByUid.allValues) {
            [tv detachHostedModule];
        }
        [pv removeFromSuperview];
    }
    [self.pageViews removeAllObjects];

    NSMutableArray<NSString *> *railSymbols = [NSMutableArray arrayWithCapacity:_pages.size()];
    for (size_t i = 0; i < _pages.size(); ++i) {
        const auto &page = _pages[i];
        CC27PageCanvasView *pv = [[CC27PageCanvasView alloc] initWithFrame:CGRectZero];
        pv.pageIndex = i;
        for (const auto &rec : page.tiles) {
            CC27TileView *tv = [[CC27TileView alloc] initWithTileRecord:rec];
            tv.delegate = self;
            tv.editing = self.editingMode;
            NSString *uid = [NSString stringWithUTF8String:rec.uid.c_str()];
            pv.tileViewsByUid[uid] = tv;
            [pv addSubview:tv];
        }
        [self.pagingScrollView addSubview:pv];
        [self.pageViews addObject:pv];
        [railSymbols addObject:[NSString stringWithUTF8String:page.symbolName.c_str()]];
    }

    if (self.currentPageIndex >= _pages.size()) {
        self.currentPageIndex = 0;
    }
    [self.pageRailView configureWithSymbolNames:railSymbols activeIndex:self.currentPageIndex];
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    // Defer native module VC adoption until shell.view is mounted inside overlayVC
    if (self.view.superview) {
        [self refreshAllPagesAndModules];
    }
}

- (void)refreshAllPagesAndModules {
    for (CC27PageCanvasView *pv in self.pageViews) {
        for (CC27TileView *tv in pv.tileViewsByUid.allValues) {
            [tv refreshContentState];
        }
    }
}

- (void)syncPreferencesAndChrome {
    CC27UserConfig cfg = [CC27Preferences.sharedPreferences currentConfig];
    BOOL hideChrome = self.nativeModuleExpanded;
    self.addEditButton.hidden = hideChrome || !cfg.showHeaderControls;
    self.powerButton.hidden = hideChrome || !cfg.showHeaderControls;
    self.pageRailView.hidden = hideChrome || !cfg.showPageRail || (_pages.size() <= 1);
}

- (void)prepareForControlCenterAppear {
    [CC27ModuleCatalog.sharedCatalog refreshFromSystemRepository];
    [self refreshAllPagesAndModules];
    [self syncPreferencesAndChrome];
}

- (void)prepareForControlCenterDisappear {
    if (self.editingMode) {
        [self setEditingMode:NO animated:NO];
    }
    [self scrollToPageIndex:0 animated:NO];
}

- (void)handleNativeModuleExpanded:(BOOL)expanded {
    self.nativeModuleExpanded = expanded;
    [UIView animateWithDuration:0.20 animations:^{
        CGFloat alpha = expanded ? 0.0 : 1.0;
        self.addEditButton.alpha = alpha;
        self.powerButton.alpha = alpha;
        self.pageRailView.alpha = alpha;
    }];
    self.pagingScrollView.scrollEnabled = !expanded;
    [self syncPreferencesAndChrome];
}

- (void)resetToDefaultLayout {
    if (self.editingMode) {
        [self setEditingMode:NO animated:NO];
    }
    [CC27LayoutPersistence resetToDefault];
    _pages = cc27::BuildDefault27Pages();
    self.currentPageIndex = 0;
    [self rebuildAllPageViews];
    [self scrollToPageIndex:0 animated:NO];
}

#pragma mark - Edit Mode

- (void)setEditingMode:(BOOL)editingMode {
    [self setEditingMode:editingMode animated:YES];
}

- (void)setEditingMode:(BOOL)editing animated:(BOOL)animated {
    if (_editingMode == editing) return;
    _editingMode = editing;

    if (editing) {
        size_t before = _pages.size();
        cc27::EnsureTrailingEmptyPage(_pages);
        if (_pages.size() != before) {
            [self rebuildAllPageViews];
        }
    } else {
        size_t before = _pages.size();
        cc27::PruneEmptyTrailingPages(_pages);
        [CC27LayoutPersistence savePages:_pages];
        if (_pages.size() != before) {
            if (self.currentPageIndex >= _pages.size()) {
                self.currentPageIndex = _pages.size() - 1;
            }
            [self rebuildAllPageViews];
        }
    }

    NSString *headerSym = editing ? @"checkmark" : @"plus";
    [self.addEditButton setImage:CC27LoadIconImage(headerSym, nil, 16.0, UIImageSymbolWeightBold)
                        forState:UIControlStateNormal];

    for (NSUInteger i = 0; i < self.pageViews.count && i < _pages.size(); ++i) {
        CC27PageCanvasView *pv = self.pageViews[i];
        for (CC27TileView *tv in pv.tileViewsByUid.allValues) {
            tv.editing = editing;
        }
        [pv setEmptyCellsVisible:editing occupiedTiles:_pages[i].tiles];
    }

    self.addControlPill.hidden = NO;
    void (^animBlock)(void) = ^{
        self.addControlPill.alpha = editing ? 1.0 : 0.0;
        self.addControlPill.transform = editing ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.88, 0.88);
    };
    void (^doneBlock)(BOOL) = ^(BOOL finished) {
        (void)finished;
        if (!self.editingMode) self.addControlPill.hidden = YES;
    };
    if (animated) {
        [UIView animateWithDuration:kCC27EditingPulsingFadeDuration
                              delay:0.0
             usingSpringWithDamping:0.84
              initialSpringVelocity:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState
                         animations:animBlock
                         completion:doneBlock];
    } else {
        animBlock();
        doneBlock(YES);
    }
}

#pragma mark - Header & Blank-Area Actions

- (void)cc27_addEditTapped {
    UIImpactFeedbackGenerator *fb = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [fb impactOccurred];
    [self setEditingMode:!self.editingMode animated:YES];
}

- (void)cc27_powerTapped {
    UIImpactFeedbackGenerator *fb = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [fb impactOccurred];
    [UIView animateWithDuration:0.18 animations:^{
        self.powerHintPill.alpha = 1.0;
    } completion:^(__unused BOOL f) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [UIView animateWithDuration:0.24 animations:^{
                self.powerHintPill.alpha = 0.0;
            }];
        });
    }];
}

- (void)cc27_powerLongPressed:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    UIImpactFeedbackGenerator *fb = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleHeavy];
    [fb impactOccurredWithIntensity:kCC27ResizeHapticIntensity];
    [CC27ModuleHost triggerNativePowerDownFrom:self];
}

- (void)cc27_openGalleryTapped {
    CC27GalleryViewController *gallery = [[CC27GalleryViewController alloc] init];
    gallery.modalPresentationStyle = UIModalPresentationPageSheet;

    NSMutableSet<NSString *> *activeIds = [NSMutableSet set];
    if (self.currentPageIndex < _pages.size()) {
        for (const auto &t : _pages[self.currentPageIndex].tiles) {
            [activeIds addObject:[NSString stringWithUTF8String:t.moduleId.c_str()]];
        }
    }
    gallery.activePageModuleIds = activeIds;

    __weak __typeof__(self) weakSelf = self;
    gallery.onSelectItem = ^(CC27CatalogItem *item) {
        [weakSelf addCatalogItemToCurrentPage:item];
    };
    [self presentViewController:gallery animated:YES completion:nil];
}

- (void)addCatalogItemToCurrentPage:(CC27CatalogItem *)item {
    if (!item || _pages.empty()) return;
    NSUInteger targetIdx = MIN(self.currentPageIndex, (NSUInteger)_pages.size() - 1);

    uint8_t col = 0, row = 0;
    BOOL fits = cc27::FindFirstFreeSlot(_pages[targetIdx].tiles, item.defaultSize.cols, item.defaultSize.rows, col, row);
    if (!fits) {
        // Auto-place onto trailing empty page if current page is full
        cc27::EnsureTrailingEmptyPage(_pages);
        targetIdx = _pages.size() - 1;
        fits = cc27::FindFirstFreeSlot(_pages[targetIdx].tiles, item.defaultSize.cols, item.defaultSize.rows, col, row);
        if (!fits) return;
    }

    cc27::TileRecord rec;
    rec.uid = [[NSString stringWithFormat:@"tile.%@", NSUUID.UUID.UUIDString] UTF8String];
    rec.moduleId = item.moduleId.UTF8String ?: "";
    rec.sourceKind = item.sourceKind;
    rec.rect = { col, row, item.defaultSize.cols, item.defaultSize.rows };
    rec.supportedSizes = [item supportedSizes];

    if (rec.sourceKind == cc27::TileSourceKind::NativeModule) {
        [CC27ModuleHost.sharedHost ensureSystemModuleLoaded:item.moduleId];
    }

    _pages[targetIdx].tiles.push_back(rec);
    if (self.editingMode) {
        cc27::EnsureTrailingEmptyPage(_pages);
    }
    [CC27LayoutPersistence savePages:_pages];
    [self rebuildAllPageViews];
    [self scrollToPageIndex:targetIdx animated:YES];

    // Spring pop-in animation on newly added tile
    if (targetIdx < self.pageViews.count) {
        NSString *uid = [NSString stringWithUTF8String:rec.uid.c_str()];
        CC27TileView *tv = self.pageViews[targetIdx].tileViewsByUid[uid];
        if (tv) {
            tv.transform = CGAffineTransformMakeScale(0.65, 0.65);
            tv.alpha = 0.0;
            [UIView animateWithDuration:0.36
                                  delay:0.0
                 usingSpringWithDamping:0.72
                  initialSpringVelocity:0.6
                                options:UIViewAnimationOptionAllowUserInteraction
                             animations:^{
                tv.transform = CGAffineTransformIdentity;
                tv.alpha = 1.0;
            } completion:nil];
        }
    }
}

- (BOOL)pointHitsAnyTile:(CGPoint)pointInScrollView {
    if (self.currentPageIndex >= self.pageViews.count) return NO;
    CC27PageCanvasView *pv = self.pageViews[self.currentPageIndex];
    CGPoint pt = [self.pagingScrollView convertPoint:pointInScrollView toView:pv];
    for (CC27TileView *tv in pv.tileViewsByUid.allValues) {
        if (CGRectContainsPoint(tv.frame, pt)) return YES;
    }
    return NO;
}

- (void)cc27_handleBlankTap:(UITapGestureRecognizer *)gr {
    if (self.nativeModuleExpanded) return;
    CGPoint pt = [gr locationInView:self.pagingScrollView];
    if ([self pointHitsAnyTile:pt]) return;

    if (self.editingMode) {
        [self setEditingMode:NO animated:YES];
        return;
    }
    // Dismiss Control Center cleanly when tapping blank space outside edit mode
    UIViewController *ovc = self.overlayViewController;
    SEL dismissSel = NSSelectorFromString(@"dismissAnimated:withCompletionHandler:");
    if (ovc && [ovc respondsToSelector:dismissSel]) {
        ((void (*)(id, SEL, BOOL, id))objc_msgSend)(ovc, dismissSel, YES, nil);
        return;
    }
    Class sbCCCls = NSClassFromString(@"SBControlCenterController");
    SEL sharedSel = NSSelectorFromString(@"sharedInstanceIfExists");
    if (sbCCCls && [sbCCCls respondsToSelector:sharedSel]) {
        id ctrl = ((id (*)(id, SEL))objc_msgSend)(sbCCCls, sharedSel);
        SEL sbDismiss = NSSelectorFromString(@"dismissAnimated:");
        if (ctrl && [ctrl respondsToSelector:sbDismiss]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(ctrl, sbDismiss, YES);
        }
    }
}

- (void)cc27_handleBlankLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    if (self.nativeModuleExpanded) return;
    if (![CC27Preferences.sharedPreferences currentConfig].longPressBlankToEdit) return;
    CGPoint pt = [gr locationInView:self.pagingScrollView];
    if ([self pointHitsAnyTile:pt]) return;

    UIImpactFeedbackGenerator *fb = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [fb impactOccurred];
    [self setEditingMode:!self.editingMode animated:YES];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    (void)gestureRecognizer; (void)otherGestureRecognizer;
    return NO;
}

#pragma mark - Fluid Vertical Paging & Velocity Stretch

- (void)scrollToPageIndex:(NSUInteger)index animated:(BOOL)animated {
    if (_pages.empty()) return;
    if (index >= _pages.size()) index = _pages.size() - 1;
    self.currentPageIndex = index;
    [self.pageRailView setActiveIndex:index animated:animated];
    CGFloat h = self.pagingScrollView.bounds.size.height;
    if (h <= 0.0) return;

    CGPoint targetOffset = CGPointMake(0.0, index * h);
    if (animated) {
        [UIView animateWithDuration:kCC27ScrollResponse
                              delay:0.0
             usingSpringWithDamping:kCC27ScrollDamping
              initialSpringVelocity:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            self.pagingScrollView.contentOffset = targetOffset;
        } completion:nil];
    } else {
        self.pagingScrollView.contentOffset = targetOffset;
    }
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    CGFloat h = scrollView.bounds.size.height;
    if (h <= 0.0 || _pages.empty()) return;

    CGFloat pageFloat = scrollView.contentOffset.y / h;
    NSInteger clamped = MAX(0, MIN((NSInteger)_pages.size() - 1, (NSInteger)llround(pageFloat)));
    if ((NSUInteger)clamped != self.currentPageIndex) {
        self.currentPageIndex = (NSUInteger)clamped;
        [self.pageRailView setActiveIndex:self.currentPageIndex animated:YES];
    }

    // Exact iOS 27.3 subtle velocity-driven vertical stretch when overscrolling top/bottom
    if ([CC27Preferences.sharedPreferences currentConfig].enableVelocityStretch) {
        CGFloat maxY = MAX(0.0, (CGFloat)(_pages.size() - 1) * h);
        CGFloat over = 0.0;
        if (scrollView.contentOffset.y < 0.0) {
            over = -scrollView.contentOffset.y;
        } else if (scrollView.contentOffset.y > maxY) {
            over = scrollView.contentOffset.y - maxY;
        }
        CGFloat norm = MIN(over / 180.0, 1.0);
        CGFloat scaleY = 1.0 + norm * kCC27MaxPageStretchScale;
        CGFloat scaleX = 1.0 - norm * (kCC27MaxPageStretchScale * 0.45);
        for (CC27PageCanvasView *pv in self.pageViews) {
            pv.transform = (norm > 0.002) ? CGAffineTransformMakeScale(scaleX, scaleY) : CGAffineTransformIdentity;
        }
    }
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    (void)decelerate;
    // Pull-up past bottom or strong flick up on last page / pull-down past top dismisses cleanly
    if (!self.editingMode && scrollView.contentOffset.y < -88.0) {
        UIViewController *ovc = self.overlayViewController;
        SEL dismissSel = NSSelectorFromString(@"dismissAnimated:withCompletionHandler:");
        if (ovc && [ovc respondsToSelector:dismissSel]) {
            ((void (*)(id, SEL, BOOL, id))objc_msgSend)(ovc, dismissSel, YES, nil);
        }
    }
}

#pragma mark - CC27TileViewDelegate (Delete, Live Resize, Live Drag & Cross-Page Drag)

- (UIViewController *)presenterForTileView:(CC27TileView *)tileView {
    (void)tileView;
    return self;
}

- (void)tileViewDidRequestEnterEditMode:(CC27TileView *)tileView {
    (void)tileView;
    if (!self.editingMode) {
        [self setEditingMode:YES animated:YES];
    }
}

- (void)tileViewDidRequestDelete:(CC27TileView *)tileView {
    NSUInteger foundPage = NSNotFound;
    for (NSUInteger p = 0; p < self.pageViews.count && p < _pages.size(); ++p) {
        if (self.pageViews[p].tileViewsByUid[tileView.tileUid] == tileView) {
            foundPage = p;
            break;
        }
    }
    if (foundPage == NSNotFound) return;

    std::string targetUid = tileView.tileUid.UTF8String ?: "";
    auto &tiles = _pages[foundPage].tiles;
    tiles.erase(std::remove_if(tiles.begin(), tiles.end(), [&](const cc27::TileRecord &r) {
        return r.uid == targetUid;
    }), tiles.end());

    [tileView detachHostedModule];
    [self.pageViews[foundPage].tileViewsByUid removeObjectForKey:tileView.tileUid];

    [UIView animateWithDuration:0.24 animations:^{
        tileView.transform = CGAffineTransformMakeScale(0.2, 0.2);
        tileView.alpha = 0.0;
    } completion:^(__unused BOOL f) {
        [tileView removeFromSuperview];
    }];

    [self.pageViews[foundPage] setEmptyCellsVisible:self.editingMode occupiedTiles:_pages[foundPage].tiles];
    [CC27LayoutPersistence savePages:_pages];
}

#pragma mark - Live Curved-Handle Resize with Collision Reflow

- (void)tileView:(CC27TileView *)tileView resizeDidBeginAtPoint:(CGPoint)screenPoint {
    (void)screenPoint;
    if (self.currentPageIndex >= _pages.size()) return;
    self.activeResizeTile = tileView;
    self.activeResizePageIndex = self.currentPageIndex;
    _resizeSnapshotTiles = _pages[self.activeResizePageIndex].tiles;
    _resizeStartSize = { tileView.gridRect.cols, tileView.gridRect.rows };
    _resizeCurrentSnappedSize = _resizeStartSize;
    self.pagingScrollView.scrollEnabled = NO;
    [tileView.superview bringSubviewToFront:tileView];
}

- (void)tileView:(CC27TileView *)tileView resizeDidChangeTranslation:(CGPoint)translation {
    if (tileView != self.activeResizeTile || self.activeResizePageIndex >= _pages.size()) return;

    auto supported = cc27::DefaultSupportedSizesForModule(tileView.moduleId.UTF8String ?: "", tileView.sourceKind);
    auto snap = cc27::SnapResizeTarget(_resizeStartSize,
                                       translation.x,
                                       translation.y,
                                       self.cachedCellSize,
                                       kCC27GridSpacing,
                                       supported);

    if (snap.snappedSize != _resizeCurrentSnappedSize) {
        auto reflow = cc27::ReflowForResize(_resizeSnapshotTiles,
                                            tileView.tileUid.UTF8String ?: "",
                                            snap.snappedSize);
        if (reflow.ok && reflow.spilled.empty()) {
            _resizeCurrentSnappedSize = snap.snappedSize;
            _pages[self.activeResizePageIndex].tiles = reflow.tiles;

            UIImpactFeedbackGenerator *fb = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
            [fb impactOccurredWithIntensity:kCC27ResizeHapticIntensity];

            // Animate all sibling tiles smoothly out of the way in real time!
            CC27PageCanvasView *pv = self.pageViews[self.activeResizePageIndex];
            [UIView animateWithDuration:0.32
                                  delay:0.0
                 usingSpringWithDamping:kCC27ScrollSettlingDamping
                  initialSpringVelocity:0.0
                                options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                             animations:^{
                for (const auto &rec : reflow.tiles) {
                    NSString *uid = [NSString stringWithUTF8String:rec.uid.c_str()];
                    CC27TileView *other = pv.tileViewsByUid[uid];
                    if (other && other != tileView) {
                        other.frame = CC27FrameForGridRect(rec.rect, self.cachedOriginX, self.cachedOriginY, self.cachedCellSize, kCC27GridSpacing);
                        [other applyGridRect:rec.rect animated:NO];
                    } else if (other == tileView) {
                        [other applyGridRect:rec.rect animated:NO];
                    }
                }
            } completion:nil];
            [pv setEmptyCellsVisible:self.editingMode occupiedTiles:_pages[self.activeResizePageIndex].tiles];
        }
    }

    // Apply live rubber-banded visual frame tracking the user's finger smoothly
    CGRect baseFrame = CC27FrameForGridRect(tileView.gridRect, self.cachedOriginX, self.cachedOriginY, self.cachedCellSize, kCC27GridSpacing);
    baseFrame.size.width = MAX(self.cachedCellSize * 0.72, baseFrame.size.width + snap.rubberbandDX);
    baseFrame.size.height = MAX(self.cachedCellSize * 0.72, baseFrame.size.height + snap.rubberbandDY);
    tileView.frame = baseFrame;
}

- (void)tileView:(CC27TileView *)tileView resizeDidEnd:(BOOL)cancelled {
    if (tileView != self.activeResizeTile) return;
    NSUInteger pageIdx = self.activeResizePageIndex;
    self.activeResizeTile = nil;
    self.pagingScrollView.scrollEnabled = !self.nativeModuleExpanded;

    if (cancelled && pageIdx < _pages.size()) {
        _pages[pageIdx].tiles = _resizeSnapshotTiles;
    }

    if (pageIdx < _pages.size() && pageIdx < self.pageViews.count) {
        CC27PageCanvasView *pv = self.pageViews[pageIdx];
        [UIView animateWithDuration:0.34
                              delay:0.0
             usingSpringWithDamping:kCC27ScrollSettlingDamping
              initialSpringVelocity:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            for (const auto &rec : self->_pages[pageIdx].tiles) {
                NSString *uid = [NSString stringWithUTF8String:rec.uid.c_str()];
                CC27TileView *tv = pv.tileViewsByUid[uid];
                if (tv) {
                    tv.frame = CC27FrameForGridRect(rec.rect, self.cachedOriginX, self.cachedOriginY, self.cachedCellSize, kCC27GridSpacing);
                    [tv applyGridRect:rec.rect animated:NO];
                }
            }
        } completion:nil];
        [pv setEmptyCellsVisible:self.editingMode occupiedTiles:_pages[pageIdx].tiles];
        [CC27LayoutPersistence savePages:_pages];
    }
}

#pragma mark - Live Drag-to-Reorder & Cross-Page Drag

- (void)tileView:(CC27TileView *)tileView dragDidBegin:(UILongPressGestureRecognizer *)gesture {
    if (self.currentPageIndex >= self.pageViews.count) return;
    if (!self.editingMode) {
        [self setEditingMode:YES animated:YES];
    }

    self.activeDragTile = tileView;
    self.dragOriginPageIndex = self.currentPageIndex;
    self.dragCurrentPageIndex = self.currentPageIndex;
    self.pagingScrollView.scrollEnabled = NO;

    // Lift tile smoothly into floating drag overlay
    CGRect frameInOverlay = [tileView.superview convertRect:tileView.frame toView:self.dragOverlayView];
    CGPoint touchInOverlay = [gesture locationInView:self.dragOverlayView];
    self.dragTouchOffset = CGPointMake(touchInOverlay.x - CGRectGetMidX(frameInOverlay),
                                       touchInOverlay.y - CGRectGetMidY(frameInOverlay));

    [tileView removeFromSuperview];
    tileView.frame = frameInOverlay;
    [self.dragOverlayView addSubview:tileView];

    UIImpactFeedbackGenerator *fb = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [fb impactOccurred];

    [UIView animateWithDuration:0.22
                          delay:0.0
         usingSpringWithDamping:0.78
          initialSpringVelocity:0.4
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        tileView.transform = CGAffineTransformMakeScale(1.06, 1.06);
        tileView.layer.shadowColor = UIColor.blackColor.CGColor;
        tileView.layer.shadowOpacity = 0.35;
        tileView.layer.shadowRadius = 18.0;
        tileView.layer.shadowOffset = CGSizeMake(0.0, 10.0);
    } completion:nil];
}

- (void)tileView:(CC27TileView *)tileView dragDidChange:(UILongPressGestureRecognizer *)gesture {
    if (tileView != self.activeDragTile) return;
    CGPoint pt = [gesture locationInView:self.dragOverlayView];
    tileView.center = CGPointMake(pt.x - self.dragTouchOffset.x, pt.y - self.dragTouchOffset.y);

    // 1. Check top/bottom edge hold for automatic cross-page dragging
    CGFloat h = self.view.bounds.size.height;
    NSInteger edgeDir = 0;
    if (pt.y < 110.0 && self.dragCurrentPageIndex > 0) {
        edgeDir = -1;
    } else if (pt.y > h - 104.0 && self.dragCurrentPageIndex + 1 < _pages.size()) {
        edgeDir = +1;
    }
    if (edgeDir != self.pendingEdgeDirection) {
        self.pendingEdgeDirection = edgeDir;
        [self.edgePageTimer invalidate];
        self.edgePageTimer = nil;
        if (edgeDir != 0) {
            __weak __typeof__(self) weakSelf = self;
            self.edgePageTimer = [NSTimer scheduledTimerWithTimeInterval:0.45 repeats:NO block:^(__unused NSTimer *t) {
                [weakSelf performEdgeCrossPageJump];
            }];
        }
    }

    // 2. Live in-page collision reflow around dragged tile center
    if (self.dragCurrentPageIndex >= _pages.size() || self.dragCurrentPageIndex >= self.pageViews.count) return;
    CC27PageCanvasView *pv = self.pageViews[self.dragCurrentPageIndex];
    CGPoint centerInPage = [self.dragOverlayView convertPoint:tileView.center toView:pv];
    CGFloat step = self.cachedCellSize + kCC27GridSpacing;
    CGFloat tileW = tileView.gridRect.cols * self.cachedCellSize + (tileView.gridRect.cols - 1) * kCC27GridSpacing;
    CGFloat tileH = tileView.gridRect.rows * self.cachedCellSize + (tileView.gridRect.rows - 1) * kCC27GridSpacing;
    CGFloat topLeftX = centerInPage.x - tileW * 0.5;
    CGFloat topLeftY = centerInPage.y - tileH * 0.5;

    int targetCol = (int)llround((topLeftX - self.cachedOriginX) / step);
    int targetRow = (int)llround((topLeftY - self.cachedOriginY) / step);
    targetCol = MAX(0, MIN(targetCol, (int)kCC27GridCols - (int)tileView.gridRect.cols));
    targetRow = MAX(0, MIN(targetRow, (int)kCC27GridRows - (int)tileView.gridRect.rows));

    if (targetCol != (int)tileView.gridRect.col || targetRow != (int)tileView.gridRect.row) {
        auto reflow = cc27::ReflowForDrag(_pages[self.dragCurrentPageIndex].tiles,
                                          tileView.tileUid.UTF8String ?: "",
                                          targetCol,
                                          targetRow);
        if (reflow.ok && reflow.spilled.empty()) {
            _pages[self.dragCurrentPageIndex].tiles = reflow.tiles;
            UISelectionFeedbackGenerator *selFb = [[UISelectionFeedbackGenerator alloc] init];
            [selFb selectionChanged];

            [UIView animateWithDuration:0.30
                                  delay:0.0
                 usingSpringWithDamping:kCC27ScrollSettlingDamping
                  initialSpringVelocity:0.0
                                options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                             animations:^{
                for (const auto &rec : reflow.tiles) {
                    NSString *uid = [NSString stringWithUTF8String:rec.uid.c_str()];
                    CC27TileView *other = pv.tileViewsByUid[uid];
                    if (other && other != tileView) {
                        other.frame = CC27FrameForGridRect(rec.rect, self.cachedOriginX, self.cachedOriginY, self.cachedCellSize, kCC27GridSpacing);
                        [other applyGridRect:rec.rect animated:NO];
                    } else if (other == tileView) {
                        tileView.gridRect = rec.rect;
                    }
                }
            } completion:nil];
            [pv setEmptyCellsVisible:self.editingMode occupiedTiles:_pages[self.dragCurrentPageIndex].tiles];
        }
    }
}

- (void)performEdgeCrossPageJump {
    if (!self.activeDragTile || self.pendingEdgeDirection == 0) return;
    NSInteger nextIdx = (NSInteger)self.dragCurrentPageIndex + self.pendingEdgeDirection;
    self.pendingEdgeDirection = 0;
    [self.edgePageTimer invalidate];
    self.edgePageTimer = nil;

    if (nextIdx < 0 || (size_t)nextIdx >= _pages.size()) return;
    NSUInteger fromIdx = self.dragCurrentPageIndex;
    NSUInteger toIdx = (NSUInteger)nextIdx;

    if (cc27::MoveTileAcrossPages(_pages, fromIdx, toIdx, self.activeDragTile.tileUid.UTF8String ?: "", 0, 0)) {
        // Move view registry ownership from source page to destination page
        [self.pageViews[fromIdx].tileViewsByUid removeObjectForKey:self.activeDragTile.tileUid];
        self.pageViews[toIdx].tileViewsByUid[self.activeDragTile.tileUid] = self.activeDragTile;
        self.dragCurrentPageIndex = toIdx;

        // Refresh tile gridRect on destination page
        for (const auto &r : _pages[toIdx].tiles) {
            if (r.uid == (self.activeDragTile.tileUid.UTF8String ?: "")) {
                self.activeDragTile.gridRect = r.rect;
                break;
            }
        }
        [self.pageViews[fromIdx] setEmptyCellsVisible:self.editingMode occupiedTiles:_pages[fromIdx].tiles];
        [self.pageViews[toIdx] setEmptyCellsVisible:self.editingMode occupiedTiles:_pages[toIdx].tiles];

        UIImpactFeedbackGenerator *fb = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [fb impactOccurred];
        [self scrollToPageIndex:toIdx animated:YES];
    }
}

- (void)tileView:(CC27TileView *)tileView dragDidEnd:(UILongPressGestureRecognizer *)gesture {
    (void)gesture;
    if (tileView != self.activeDragTile) return;
    [self.edgePageTimer invalidate];
    self.edgePageTimer = nil;
    self.pendingEdgeDirection = 0;

    NSUInteger targetPage = MIN(self.dragCurrentPageIndex, (NSUInteger)self.pageViews.count - 1);
    CC27PageCanvasView *pv = self.pageViews[targetPage];
    CGRect finalInPage = CC27FrameForGridRect(tileView.gridRect, self.cachedOriginX, self.cachedOriginY, self.cachedCellSize, kCC27GridSpacing);
    CGRect finalInOverlay = [pv convertRect:finalInPage toView:self.dragOverlayView];

    self.activeDragTile = nil;
    self.pagingScrollView.scrollEnabled = !self.nativeModuleExpanded;

    [UIView animateWithDuration:0.32
                          delay:0.0
         usingSpringWithDamping:kCC27ScrollSettlingDamping
          initialSpringVelocity:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        tileView.transform = CGAffineTransformIdentity;
        tileView.frame = finalInOverlay;
        tileView.layer.shadowOpacity = 0.0;
    } completion:^(__unused BOOL f) {
        [tileView removeFromSuperview];
        tileView.frame = finalInPage;
        [pv addSubview:tileView];
        [tileView applyGridRect:tileView.gridRect animated:NO];
        if (self.editingMode) {
            size_t before = self->_pages.size();
            cc27::EnsureTrailingEmptyPage(self->_pages);
            if (self->_pages.size() != before) {
                [self rebuildAllPageViews];
            }
        }
        [CC27LayoutPersistence savePages:self->_pages];
    }];
}

@end
