#pragma once
#import <UIKit/UIKit.h>
#import "CC27ControlActions.h"
#include "../common/CC27Metrics.h"

NS_ASSUME_NONNULL_BEGIN

@interface CC27GridTileItem : NSObject
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, assign) CC27ControlKind controlKind;
@property (nonatomic, assign) CC27GridRect rect;
@end

@interface CC27PageModel : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *symbolName;
@property (nonatomic, strong) NSMutableArray<CC27GridTileItem *> *tiles;
@end

@interface CC27LayoutStore : NSObject
+ (instancetype)sharedStore;
@property (nonatomic, readonly) NSArray<CC27PageModel *> *pages;
- (BOOL)resizeTileWithIdentifier:(NSString *)identifier onPage:(NSUInteger)pageIndex toCols:(uint8_t)cols rows:(uint8_t)rows;
- (BOOL)addControlKind:(CC27ControlKind)kind toPage:(NSUInteger)pageIndex;
- (void)removeTileWithIdentifier:(NSString *)identifier onPage:(NSUInteger)pageIndex;
- (void)resetToDefaults;
- (void)save;
@end

// 27.3 Header Pocket (+ edit/gallery & long-press Power button) in live Liquid Glass
@interface CC27HeaderOverlayView : UIView
@property (nonatomic, copy, nullable) void (^onTapAddButton)(void);
@property (nonatomic, copy, nullable) void (^onTriggerPowerButton)(void);
@property (nonatomic, assign) BOOL editing;
- (void)refreshGlass;
@end

// 27.3 Right-Edge Vertical Page Indicator Rail
@interface CC27PageRailView : UIView
@property (nonatomic, assign) NSUInteger selectedPageIndex;
@property (nonatomic, copy, nullable) void (^onSelectPage)(NSUInteger index);
- (void)configureWithPages:(NSArray<CC27PageModel *> *)pages;
- (void)refreshGlass;
@end

// 27.3 Curved Arc Resize Handle + Pulsing Edit Border
@interface CC27ResizeHandleView : UIView
@property (nonatomic, copy, nullable) void (^onResizeDelta)(CGPoint translation, BOOL ended);
@end

// 27.3 Gallery Glass Sheet + Secondary Pages (Media / Connectivity) Overlay
@interface CC27SecondaryPageOverlayView : UIView
@property (nonatomic, weak, nullable) UIViewController *presenter;
@property (nonatomic, assign) BOOL editing;
- (void)displayPage:(CC27PageModel *)page pageIndex:(NSUInteger)pageIndex;
- (void)refreshAllGlass;
@end

@interface CC27GallerySheetView : UIView
@property (nonatomic, copy, nullable) void (^onSelectControl)(CC27ControlKind kind);
@property (nonatomic, copy, nullable) void (^onDismiss)(void);
- (void)presentAnimatedInView:(UIView *)parent;
- (void)dismissAnimated;
@end

NS_ASSUME_NONNULL_END
