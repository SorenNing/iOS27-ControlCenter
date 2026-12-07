#pragma once
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include "../common/CC27Protocol.h"

NS_ASSUME_NONNULL_BEGIN

@interface CC27GlassSurfaceView : UIView

@property (nonatomic, assign) CC27GlassStyle glassStyle;
@property (nonatomic, assign) CC27GlassShape glassShape;
@property (nonatomic, assign) CGFloat customCornerRadius;
@property (nonatomic, assign, getter=isExpandedOrDragging) BOOL expandedOrDragging;
@property (nonatomic, readonly) BOOL isUsingLiveBackboardGlass;

- (instancetype)initWithStyle:(CC27GlassStyle)style shape:(CC27GlassShape)shape;
- (void)applyCornerRadius:(CGFloat)radius continuous:(BOOL)continuous;
- (void)refreshAppearanceAndPerformance;
- (void)prepareForExpansionOrDrag:(BOOL)active;

@end

// Reversibly hide/pause occluded native MTMaterialView / backdrop layers inside a tile
void CC27SetNativeBackdropPaused(UIView * _Nullable containerView, BOOL paused, UIView * _Nullable excludeSubtree);

// Runtime-safe CAFilter construction
id _Nullable CC27CreateCAFilterWithType(NSString *filterType);

NS_ASSUME_NONNULL_END
