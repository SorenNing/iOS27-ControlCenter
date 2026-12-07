#pragma once
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include "../common/CC27Protocol.h"

NS_ASSUME_NONNULL_BEGIN

// Shared backdrop group name for coplanar CC grid tiles (collapses ~20+ captures into 1)
FOUNDATION_EXTERN NSString * const kCC27GridSharedBackdropGroupName;

@interface CC27GlassSurfaceView : UIView

@property (nonatomic, assign) CC27GlassStyle glassStyle;
@property (nonatomic, assign) CC27GlassShape glassShape;
@property (nonatomic, assign) CGFloat customCornerRadius;
@property (nonatomic, copy, nullable) NSString *backdropGroupName;
@property (nonatomic, assign, getter=isExpandedOrDragging) BOOL expandedOrDragging;
@property (nonatomic, readonly) BOOL isUsingLiveBackboardGlass;

- (instancetype)initWithStyle:(CC27GlassStyle)style shape:(CC27GlassShape)shape;
- (void)applyCornerRadius:(CGFloat)radius continuous:(BOOL)continuous;
- (void)refreshAppearanceAndPerformance;
- (void)prepareForExpansionOrDrag:(BOOL)active;

@end

// Reversible native backdrop pausing (eliminates ~25 dead native MTMaterialView blur passes)
void CC27SetNativeBackdropPaused(UIView * _Nullable containerView, BOOL paused, UIView * _Nullable excludeSubtree);

// Runtime-safe CAFilter construction
id _Nullable CC27CreateCAFilterWithType(NSString *filterType);

NS_ASSUME_NONNULL_END
