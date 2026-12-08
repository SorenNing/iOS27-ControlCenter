#import "CC27PageRailView.h"
#import "CC27Assets.h"

@interface CC27PageRailView ()
@property (nonatomic, copy) NSArray<NSString *> *symbolNames;
@property (nonatomic, strong) NSMutableArray<UIImageView *> *iconViews;
@property (nonatomic, strong) UIView *activePill;
@property (nonatomic, assign) NSUInteger activeIndex;
@property (nonatomic, strong) UISelectionFeedbackGenerator *feedback;
@end

@implementation CC27PageRailView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        _iconViews = [NSMutableArray array];
        _feedback = [[UISelectionFeedbackGenerator alloc] init];

        _activePill = [[UIView alloc] initWithFrame:CGRectZero];
        _activePill.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.18];
        _activePill.layer.cornerRadius = 12.0;
        _activePill.userInteractionEnabled = NO;
        [self addSubview:_activePill];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onTap:)];
        [self addGestureRecognizer:tap];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan:)];
        [self addGestureRecognizer:pan];
    }
    return self;
}

- (void)configureWithSymbolNames:(NSArray<NSString *> *)symbolNames activeIndex:(NSUInteger)activeIndex {
    self.symbolNames = symbolNames ?: @[];
    for (UIImageView *iv in self.iconViews) {
        [iv removeFromSuperview];
    }
    [self.iconViews removeAllObjects];

    for (NSString *sym in self.symbolNames) {
        UIImage *img = CC27LoadIconImage(sym, nil, 13.0, UIImageSymbolWeightBold);
        UIImageView *iv = [[UIImageView alloc] initWithImage:img];
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.userInteractionEnabled = NO;
        [self addSubview:iv];
        [self.iconViews addObject:iv];
    }

    _activeIndex = (self.symbolNames.count > 0) ? MIN(activeIndex, self.symbolNames.count - 1) : 0;
    [self updateIconStylesAnimated:NO];
    [self setNeedsLayout];
}

- (void)setActiveIndex:(NSUInteger)activeIndex animated:(BOOL)animated {
    if (self.symbolNames.count == 0) return;
    NSUInteger clamped = MIN(activeIndex, self.symbolNames.count - 1);
    if (_activeIndex == clamped) return;
    _activeIndex = clamped;
    [self updateIconStylesAnimated:animated];
}

- (void)updateIconStylesAnimated:(BOOL)animated {
    auto apply = ^{
        for (NSUInteger i = 0; i < self.iconViews.count; ++i) {
            UIImageView *iv = self.iconViews[i];
            BOOL active = (i == self.activeIndex);
            iv.tintColor = active ? UIColor.whiteColor : [UIColor colorWithWhite:1.0 alpha:0.38];
            iv.transform = active ? CGAffineTransformMakeScale(1.14, 1.14) : CGAffineTransformIdentity;
        }
        if (self.activeIndex < self.iconViews.count) {
            UIImageView *cur = self.iconViews[self.activeIndex];
            self.activePill.hidden = NO;
            self.activePill.center = cur.center;
        } else {
            self.activePill.hidden = YES;
        }
    };

    if (animated) {
        [UIView animateWithDuration:0.24 delay:0.0 usingSpringWithDamping:0.82 initialSpringVelocity:0.0 options:UIViewAnimationOptionBeginFromCurrentState animations:apply completion:nil];
    } else {
        apply();
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    NSUInteger count = self.iconViews.count;
    if (count == 0) {
        self.activePill.hidden = YES;
        return;
    }

    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat itemStep = MIN(30.0, (h - 12.0) / (CGFloat)count);
    CGFloat totalH = itemStep * (CGFloat)count;
    CGFloat startY = (h - totalH) * 0.5;

    for (NSUInteger i = 0; i < count; ++i) {
        UIImageView *iv = self.iconViews[i];
        CGFloat cy = startY + itemStep * ((CGFloat)i + 0.5);
        iv.bounds = CGRectMake(0.0, 0.0, 16.0, 16.0);
        iv.center = CGPointMake(w * 0.5, cy);
    }

    self.activePill.bounds = CGRectMake(0.0, 0.0, 24.0, 24.0);
    if (self.activeIndex < count) {
        self.activePill.hidden = NO;
        self.activePill.center = self.iconViews[self.activeIndex].center;
    }
}

- (NSUInteger)indexForPoint:(CGPoint)pt {
    if (self.iconViews.count == 0) return 0;
    NSUInteger bestIdx = 0;
    CGFloat bestDist = CGFLOAT_MAX;
    for (NSUInteger i = 0; i < self.iconViews.count; ++i) {
        CGFloat d = fabs(pt.y - self.iconViews[i].center.y);
        if (d < bestDist) {
            bestDist = d;
            bestIdx = i;
        }
    }
    return bestIdx;
}

- (void)onTap:(UITapGestureRecognizer *)tap {
    if (self.iconViews.count == 0) return;
    NSUInteger idx = [self indexForPoint:[tap locationInView:self]];
    if (idx != self.activeIndex) {
        [self.feedback selectionChanged];
        [self setActiveIndex:idx animated:YES];
    }
    if (self.onSelectPageIndex) {
        self.onSelectPageIndex(idx);
    }
}

- (void)onPan:(UIPanGestureRecognizer *)pan {
    if (self.iconViews.count == 0) return;
    if (pan.state == UIGestureRecognizerStateBegan) {
        [self.feedback prepare];
    }
    if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) {
        NSUInteger idx = [self indexForPoint:[pan locationInView:self]];
        if (idx != self.activeIndex) {
            [self.feedback selectionChanged];
            [self setActiveIndex:idx animated:YES];
            if (self.onSelectPageIndex) {
                self.onSelectPageIndex(idx);
            }
        }
    }
}

@end
