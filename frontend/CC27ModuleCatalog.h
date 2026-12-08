#pragma once

#import <UIKit/UIKit.h>
#include "../common/CC27GridModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface CC27CatalogItem : NSObject

@property (nonatomic, copy) NSString *moduleId;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *englishKeywords;
@property (nonatomic, copy) NSString *category;
@property (nonatomic, copy) NSString *symbolName;
@property (nonatomic, copy, nullable) NSString *pdfName;
@property (nonatomic, copy, nullable) NSString *launchBundleId;
@property (nonatomic, strong) UIColor *accentColor;
@property (nonatomic, assign) cc27::TileSourceKind sourceKind;
@property (nonatomic, assign) cc27::GridSize defaultSize;
@property (nonatomic, strong, nullable) NSBundle *moduleBundle;

- (std::vector<cc27::GridSize>)supportedSizes;
- (UIImage *)previewIconWithPointSize:(CGFloat)pointSize;
- (NSString *)supportedSizesSummary;

@end

@interface CC27ModuleCatalog : NSObject

+ (instancetype)sharedCatalog;

- (void)refreshFromSystemRepository;
- (NSArray<CC27CatalogItem *> *)allItems;
- (NSArray<NSString *> *)orderedCategories;
- (NSArray<CC27CatalogItem *> *)itemsInCategory:(NSString *)category matchingQuery:(nullable NSString *)query;
- (nullable CC27CatalogItem *)itemForModuleId:(NSString *)moduleId;

@end

NS_ASSUME_NONNULL_END
