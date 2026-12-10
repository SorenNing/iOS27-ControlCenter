#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/** Standalone, noninteractive native GPU liquid-glass renderer (iOS 13+).
 * Does not hook anything or modify its host/superview's size, radius or background.
 * All UIKit use, including property access, must occur on the main thread.
 * The caller retains its original background until ready becomes YES. ready is
 * KVO-observable; it becomes NO on invalid geometry or detachment.
 * Static and expand/collapse transitions share the exact same live CoreAnimation
 * layer stack (single shared UIBlurEffectStyleLight + dual tint + horizontal-masked
 * outer contour + dual-stage top/bottom plusL highlights) with zero CPU rasterization,
 * zero second per-card Gaussian backdrop pass, and zero layer swapping.
 */
API_AVAILABLE(ios(13.0))
@interface C27GlassView : UIView

/** Outer contour radius in points, clamped to half the shorter side.
 * Default CGFLOAT_MAX means a capsule, or a circle for square bounds.
 * Nonfinite assignments restore that default; negative values become zero.
 */
@property(nonatomic) CGFloat glassCornerRadius;
/** Match the native continuous/circular contour. */
@property(nonatomic) BOOL glassContinuousCorners;
/** Optional Z-plane-isolated backdrop group name for non-overlapping Light plates. */
@property(nonatomic, copy, nullable) NSString *glassBackdropGroupName;
- (void)followTransitionBounds:(CGRect)bounds radius:(CGFloat)radius;
- (void)endTransitionGeometry;
/** Native slider/media geometry is mirrored in the source addAnimation transaction.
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

/** YES only after the Light material and live GPU rim layers are laid out in a window.
 * Never signals readiness from init.
 */
@property(nonatomic, readonly) BOOL ready;
/** Called on the main thread when rendering becomes ready or is revoked. */
@property(nonatomic, copy, nullable) void (^readinessChanged)(C27GlassView *view);
/** No-op compatibility hook (zero CPU raster cache is retained). */
+ (void)trimMemoryCaches;

@end

NS_ASSUME_NONNULL_END
