#import "CC27GalleryViewController.h"
#import "CC27ModuleCatalog.h"
#import "CC27Assets.h"

@interface CC27GalleryCell : UICollectionViewCell
@property (nonatomic, strong) UIView *cardBg;
@property (nonatomic, strong) UIView *iconBadge;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *addedBadge;
- (void)configureWithItem:(CC27CatalogItem *)item alreadyOnPage:(BOOL)alreadyOnPage;
@end

@implementation CC27GalleryCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _cardBg = [[UIView alloc] initWithFrame:CGRectZero];
        _cardBg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.11];
        _cardBg.layer.cornerRadius = 18.0;
        _cardBg.layer.cornerCurve = kCACornerCurveContinuous;
        [self.contentView addSubview:_cardBg];

        _iconBadge = [[UIView alloc] initWithFrame:CGRectZero];
        _iconBadge.layer.cornerRadius = 21.0;
        [_cardBg addSubview:_iconBadge];

        _iconView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.tintColor = UIColor.whiteColor;
        [_iconBadge addSubview:_iconView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
        _titleLabel.textColor = UIColor.whiteColor;
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_cardBg addSubview:_titleLabel];

        _metaLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _metaLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightRegular];
        _metaLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.62];
        _metaLabel.numberOfLines = 1;
        [_cardBg addSubview:_metaLabel];

        _addedBadge = [[UILabel alloc] initWithFrame:CGRectZero];
        _addedBadge.font = [UIFont systemFontOfSize:10.0 weight:UIFontWeightSemibold];
        _addedBadge.textColor = [UIColor colorWithWhite:1.0 alpha:0.88];
        _addedBadge.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.18];
        _addedBadge.textAlignment = NSTextAlignmentCenter;
        _addedBadge.text = @"已添加";
        _addedBadge.layer.cornerRadius = 8.0;
        _addedBadge.clipsToBounds = YES;
        [_cardBg addSubview:_addedBadge];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.contentView.bounds;
    self.cardBg.frame = b;

    CGFloat badge = 42.0;
    self.iconBadge.frame = CGRectMake(12.0, (b.size.height - badge) * 0.5, badge, badge);
    self.iconBadge.layer.cornerRadius = badge * 0.5;
    CGFloat iconSide = 22.0;
    self.iconView.frame = CGRectMake((badge - iconSide) * 0.5, (badge - iconSide) * 0.5, iconSide, iconSide);

    CGFloat tx = CGRectGetMaxX(self.iconBadge.frame) + 10.0;
    CGFloat tw = MAX(b.size.width - tx - 10.0, 24.0);
    self.titleLabel.frame = CGRectMake(tx, (b.size.height - 34.0) * 0.5, tw, 18.0);
    self.metaLabel.frame = CGRectMake(tx, CGRectGetMaxY(self.titleLabel.frame) + 2.0, tw, 14.0);
    self.addedBadge.frame = CGRectMake(b.size.width - 48.0, 8.0, 40.0, 16.0);
}

- (void)configureWithItem:(CC27CatalogItem *)item alreadyOnPage:(BOOL)alreadyOnPage {
    self.titleLabel.text = item.displayName;
    self.metaLabel.text = [item supportedSizesSummary];
    self.addedBadge.hidden = !alreadyOnPage;

    UIColor *accent = item.accentColor ?: UIColor.systemBlueColor;
    self.iconBadge.backgroundColor = [accent colorWithAlphaComponent:0.85];
    UIImage *img = [item previewIconWithPointSize:20.0];
    if (item.sourceKind == cc27::TileSourceKind::AppLauncher) {
        self.iconView.image = img;
        self.iconBadge.backgroundColor = UIColor.clearColor;
        self.iconView.layer.cornerRadius = 6.0;
        self.iconView.clipsToBounds = YES;
    } else {
        self.iconView.image = [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        self.iconView.layer.cornerRadius = 0.0;
        self.iconView.clipsToBounds = NO;
    }
}

@end

@interface CC27GallerySectionHeader : UICollectionReusableView
@property (nonatomic, strong) UILabel *label;
@end

@implementation CC27GallerySectionHeader
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _label = [[UILabel alloc] initWithFrame:CGRectZero];
        _label.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightBold];
        _label.textColor = [UIColor colorWithWhite:1.0 alpha:0.78];
        [self addSubview:_label];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    self.label.frame = CGRectMake(4.0, 6.0, self.bounds.size.width - 8.0, self.bounds.size.height - 8.0);
}
@end

@interface CC27GalleryViewController () <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UISearchBarDelegate>
@property (nonatomic, strong) UIVisualEffectView *bgBlur;
@property (nonatomic, strong) UIView *grabberView;
@property (nonatomic, strong) UILabel *headerTitle;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UICollectionView *collectionView;
@property (nonatomic, strong) NSArray<NSString *> *visibleCategories;
@property (nonatomic, strong) NSDictionary<NSString *, NSArray<CC27CatalogItem *> *> *itemsByCategory;
@property (nonatomic, copy) NSString *searchQuery;
@end

@implementation CC27GalleryViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;

    self.bgBlur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
    self.bgBlur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.bgBlur.frame = self.view.bounds;
    [self.view addSubview:self.bgBlur];

    self.grabberView = [[UIView alloc] initWithFrame:CGRectZero];
    self.grabberView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    self.grabberView.layer.cornerRadius = 2.5;
    [self.view addSubview:self.grabberView];

    self.headerTitle = [[UILabel alloc] initWithFrame:CGRectZero];
    self.headerTitle.text = @"添加控制项";
    self.headerTitle.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightBold];
    self.headerTitle.textColor = UIColor.whiteColor;
    [self.view addSubview:self.headerTitle];

    self.closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.closeButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    self.closeButton.tintColor = UIColor.whiteColor;
    self.closeButton.layer.cornerRadius = 15.0;
    [self.closeButton setImage:CC27LoadIconImage(@"xmark", nil, 13.0, UIImageSymbolWeightBold) forState:UIControlStateNormal];
    [self.closeButton addTarget:self action:@selector(cc27_closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.closeButton];

    self.searchBar = [[UISearchBar alloc] initWithFrame:CGRectZero];
    self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.searchBar.barStyle = UIBarStyleBlack;
    self.searchBar.placeholder = @"搜索控制项（支持中文 / 英文）";
    self.searchBar.delegate = self;
    self.searchBar.tintColor = UIColor.whiteColor;
    [self.view addSubview:self.searchBar];

    UICollectionViewFlowLayout *layout = [[UICollectionViewFlowLayout alloc] init];
    layout.minimumLineSpacing = 10.0;
    layout.minimumInteritemSpacing = 10.0;
    layout.sectionInset = UIEdgeInsetsMake(4.0, 0.0, 14.0, 0.0);

    self.collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    self.collectionView.backgroundColor = UIColor.clearColor;
    self.collectionView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.collectionView.dataSource = self;
    self.collectionView.delegate = self;
    [self.collectionView registerClass:CC27GalleryCell.class forCellWithReuseIdentifier:@"CC27GalleryCell"];
    [self.collectionView registerClass:CC27GallerySectionHeader.class
            forSupplementaryViewOfKind:UICollectionElementKindSectionHeader
                   withReuseIdentifier:@"CC27GallerySectionHeader"];
    [self.view addSubview:self.collectionView];

    [CC27ModuleCatalog.sharedCatalog refreshFromSystemRepository];
    [self rebuildFilteredData];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    self.bgBlur.frame = b;

    CGFloat top = MAX(self.view.safeAreaInsets.top, 10.0);
    self.grabberView.frame = CGRectMake((b.size.width - 38.0) * 0.5, top, 38.0, 5.0);
    self.headerTitle.frame = CGRectMake(20.0, top + 16.0, b.size.width - 80.0, 26.0);
    self.closeButton.frame = CGRectMake(b.size.width - 50.0, top + 14.0, 30.0, 30.0);
    self.searchBar.frame = CGRectMake(12.0, CGRectGetMaxY(self.headerTitle.frame) + 8.0, b.size.width - 24.0, 44.0);
    CGFloat colY = CGRectGetMaxY(self.searchBar.frame) + 6.0;
    self.collectionView.frame = CGRectMake(16.0, colY, b.size.width - 32.0, MAX(b.size.height - colY, 40.0));
    self.collectionView.contentInset = UIEdgeInsetsMake(0.0, 0.0, self.view.safeAreaInsets.bottom + 24.0, 0.0);
}

- (void)rebuildFilteredData {
    CC27ModuleCatalog *cat = CC27ModuleCatalog.sharedCatalog;
    NSMutableArray<NSString *> *cats = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSArray<CC27CatalogItem *> *> *map = [NSMutableDictionary dictionary];
    for (NSString *c in [cat orderedCategories]) {
        NSArray<CC27CatalogItem *> *items = [cat itemsInCategory:c matchingQuery:self.searchQuery];
        if (items.count > 0) {
            [cats addObject:c];
            map[c] = items;
        }
    }
    self.visibleCategories = [cats copy];
    self.itemsByCategory = [map copy];
    [self.collectionView reloadData];
}

- (void)cc27_closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - UISearchBarDelegate

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    (void)searchBar;
    self.searchQuery = searchText;
    [self rebuildFilteredData];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}

#pragma mark - UICollectionViewDataSource & FlowLayout

- (NSInteger)numberOfSectionsInCollectionView:(UICollectionView *)collectionView {
    (void)collectionView;
    return (NSInteger)self.visibleCategories.count;
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    (void)collectionView;
    NSString *cat = self.visibleCategories[(NSUInteger)section];
    return (NSInteger)self.itemsByCategory[cat].count;
}

- (__kindof UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                           cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    CC27GalleryCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"CC27GalleryCell" forIndexPath:indexPath];
    NSString *cat = self.visibleCategories[(NSUInteger)indexPath.section];
    CC27CatalogItem *item = self.itemsByCategory[cat][(NSUInteger)indexPath.item];
    BOOL onPage = [self.activePageModuleIds containsObject:item.moduleId];
    [cell configureWithItem:item alreadyOnPage:onPage];
    return cell;
}

- (UICollectionReusableView *)collectionView:(UICollectionView *)collectionView
           viewForSupplementaryElementOfKind:(NSString *)kind
                                 atIndexPath:(NSIndexPath *)indexPath {
    CC27GallerySectionHeader *hdr = [collectionView dequeueReusableSupplementaryViewOfKind:kind
                                                                       withReuseIdentifier:@"CC27GallerySectionHeader"
                                                                              forIndexPath:indexPath];
    hdr.label.text = self.visibleCategories[(NSUInteger)indexPath.section];
    return hdr;
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)collectionViewLayout
referenceSizeForHeaderInSection:(NSInteger)section {
    (void)collectionViewLayout; (void)section;
    return CGSizeMake(collectionView.bounds.size.width, 30.0);
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)collectionViewLayout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    (void)collectionViewLayout; (void)indexPath;
    CGFloat w = floor((collectionView.bounds.size.width - 10.0) * 0.5);
    return CGSizeMake(MAX(w, 120.0), 66.0);
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [collectionView deselectItemAtIndexPath:indexPath animated:YES];
    NSString *cat = self.visibleCategories[(NSUInteger)indexPath.section];
    CC27CatalogItem *item = self.itemsByCategory[cat][(NSUInteger)indexPath.item];
    UIImpactFeedbackGenerator *fb = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [fb impactOccurred];
    void (^cb)(CC27CatalogItem *) = self.onSelectItem;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb(item);
    }];
}

@end
