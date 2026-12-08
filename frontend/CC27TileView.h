#pragma once

#import <UIKit/UIKit.h>
#include "../common/CC27GridModel.h"

NS_ASSUME_NONNULL_BEGIN

@class CC27TileView;

@protocol CC27TileViewDelegate <NSObject>
- (void)tileViewDidRequestDelete:(CC27TileView *)tileView;
- (void)tileView:(CC27TileView *)tileView resizeDidBeginAtPoint:(CGPoint)screenPoint;
- (void)tileView:(CC27TileView *)tileView resizeDidChangeTranslation:(CGPoint)translation;
- (void)tileView:(CC27TileView *)tileView resizeDidEnd:(BOOL)cancelled;
- (void)tileView:(CC27TileView *)tileView dragDidBegin:(UILongPressGestureRecognizer *)gesture;
- (void)tileView:(CC27TileView *)tileView dragDidChange:(UILongPressGestureRecognizer *)gesture;
- (void)tileView:(CC27TileView *)tileView dragDidEnd:(UILongPressGestureRecognizer *)gesture;
- (void)tileViewDidRequestEnterEditMode:(CC27TileView *)tileView;
- (nullable UIViewController *)presenterForTileView:(CC27TileView *)tileView;
@end

// Unified iOS 27.3 Control Center Tile View (Pure Native MTMaterialView — ZERO glass shader)
// Hosts:
//  - Real native CCUIContentModuleContainerViewController (Apple + Jailbreak modules)
//  - 27.3 standalone connectivity toggles with real state + long-press expanded menu
//  - Full 27.3 MediaRemote player card
//  - System actions & App launchers
// Plus full 27.3 editing chrome: jiggle animation, top-left '-' delete button, bottom-right curved resize handle.
@interface CC27TileView : UIView

@property (nonatomic, weak, nullable) id<CC27TileViewDelegate> delegate;
@property (nonatomic, copy, readonly) NSString *tileUid;
@property (nonatomic, copy, readonly) NSString *moduleId;
@property (nonatomic, assign, readonly) cc27::TileSourceKind sourceKind;
@property (nonatomic, assign) cc27::GridRect gridRect;
@property (nonatomic, assign, getter=isEditing) BOOL editing;

- (instancetype)initWithTileRecord:(const cc27::TileRecord &)record;

// Updates grid size & corner radius and refreshes adaptive 1x1 / 2x1 / 4x1 / 2x2 layout
- (void)applyGridRect:(cc27::GridRect)rect animated:(BOOL)animated;

// Attempts to mount/re-mount native CCUIContentModuleContainerViewController or refresh live connectivity/media state
- (void)refreshContentState;

// Detaches any adopted native module view cleanly before removal
- (void)detachHostedModule;

@end

NS_ASSUME_NONNULL_END
