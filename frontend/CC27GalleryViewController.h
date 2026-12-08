#pragma once

#import <UIKit/UIKit.h>

@class CC27CatalogItem;

NS_ASSUME_NONNULL_BEGIN

// Full iOS 27.3 Control Gallery Sheet:
// Live search (Chinese + English + bundle ID), categorized real system & 3rd-party modules,
// 27.3 standalone connectivity toggles, media card, system actions & app launchers.
@interface CC27GalleryViewController : UIViewController

@property (nonatomic, copy, nullable) NSSet<NSString *> *activePageModuleIds;
@property (nonatomic, copy, nullable) void (^onSelectItem)(CC27CatalogItem *item);

@end

NS_ASSUME_NONNULL_END
