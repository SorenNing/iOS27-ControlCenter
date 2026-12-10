#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/** Standalone, noninteractive visual renderer (iOS 13+).
 * Does not hook anything or modify its host/superview's size, radius or background.
 * All UIKit use, including property access, must occur on the main thread.
 * The caller retains its original background until ready becomes YES. ready is
 * KVO-observable; it becomes NO on invalid geometry, failure, or detachment.
 * Cold preparation is asynchronous. Active transitions use a bounded sprite
 * rendered at the current radius and sampling scale, rather than an old contour.
 * Changes notify the binding through readinessChanged.
 * Material is UIBlurEffectStyleLight with three independently owned tint layers.
 * An optional transparent native Gaussian backdrop is confined to this plate;
 * unsupported hosts keep Light. Configuration is not compositor verification.
 */
API_AVAILABLE(ios(13.0))
@interface C27GlassView : UIView

/** Outer contour radius in points, clamped to half the shorter side.
 * Default CGFLOAT_MAX means a capsule, or a circle for square bounds.
 * Nonfinite assignments restore that default; negative values become zero.
 * Geometry is in points, independently of raster sampling resolution.
 */
@property(nonatomic) CGFloat glassCornerRadius;
/** Match the native continuous/circular contour. */
@property(nonatomic) BOOL glassContinuousCorners;
/** Optional Z-plane-isolated backdrop group name for non-overlapping Light plates. */
@property(nonatomic, copy, nullable) NSString *glassBackdropGroupName;
/** Suspend underlying backdrop capture when off-screen or occluded by an expanded card. */
@property(nonatomic) BOOL glassBackdropSuspended;
- (void)followTransitionBounds:(CGRect)bounds radius:(CGFloat)radius;
- (void)endTransitionGeometry;
/** Native slider geometry is mirrored in the source addAnimation transaction.
 * The model stays at the native model endpoint; no presentation-to-model replay.
 * Unsupported animation representations return NO before any owned layer write.
 */
- (BOOL)prepareNativeClockBounds:(CGRect)bounds radius:(CGFloat)radius;
- (BOOL)copyNativeClockAnimation:(CAAnimation *)animation forKey:(NSString *)key
                      fromLayer:(CALayer *)source inside:(BOOL)inside;
- (BOOL)copyNativeClockAnimation:(CAAnimation *)animation forKey:(NSString *)key
                      fromLayer:(CALayer *)source inside:(BOOL)inside
                  capsuleRadius:(BOOL)capsuleRadius;
- (void)removeNativeClockAnimationForKey:(NSString *)key;
- (void)removeAllNativeClockAnimations;
- (void)reconcileNativeClockWithSource:(nullable CALayer *)source;
/** Crossfade smoothly back to the full SDF raster once visual motion has settled. */
- (void)settleTransitionRimEarly;

/** YES only after the Light material and decorative layers are installed.
 * After the initial raster, a current-radius optical sprite follows active resizing.
 * Never signals readiness from init.
 * An oversized or failed raster leaves this NO; the host background is untouched.
 */
@property(nonatomic, readonly) BOOL ready;
/** Called on the main thread when rendering becomes ready or is revoked. */
@property(nonatomic, copy, nullable) void (^readinessChanged)(C27GlassView *view);
/** Release unused global raster cache entries under memory pressure. */
+ (void)trimMemoryCaches;
/** Sync underlying CABackdropLayer enabled state with visibility and opacity. */
- (void)c27SyncBackdropActive;

@end

NS_ASSUME_NONNULL_END
