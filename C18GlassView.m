#import "C18GlassView.h"
#import "C18GlassMath.h"
#import "C18GaussianBackdrop.h"
#import "C18SliderAnimation.h"
#import <QuartzCore/QuartzCore.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>

/* Adapted visually from ning682/GlassPlatter, GlassPlatterView.swift.
 * CPU-only edge/shadow rasters; UIKit Light plus an optional, module-local
 * native Gaussian backdrop. No foreground-content or full-screen filter.
 * Every static helper is defined before its first use. */
static const CGFloat C18BodyInset = 2.0 / 3.0;
static const CGFloat C18EdgeMargin = 2.0;
static const CGFloat C18ShadowMargin = 17.0; /* ceil(3*2.8 + 8.03) */
static const size_t C18MaxDimension = 2048;
static const size_t C18MaxPixels = 1024 * 1024;
static const NSUInteger C18CacheLimit = 48 * 1024 * 1024;
static const NSUInteger C18CacheEntries = 32;

typedef struct {
    CGFloat width, height, radius, scale, shadowScale;
    size_t edgeWidth, edgeHeight, shadowWidth, shadowHeight;
    BOOL dark, continuous;
} C18GlassSpec;

@interface C18GlassRequest : NSObject {
@public
    atomic_bool cancelled;
}
@property(nonatomic) C18GlassSpec spec;
@property(nonatomic, copy) NSString *key;
@end
@implementation C18GlassRequest
- (instancetype)init {
    if ((self = [super init])) atomic_init(&cancelled, false);
    return self;
}
@end

@interface C18GlassRaster : NSObject {
@public
    CGImageRef shade, glow, shadow;
}
@property(nonatomic) NSUInteger cost;
@end
@implementation C18GlassRaster
- (void)dealloc {
    if (shade) CGImageRelease(shade);
    if (glow) CGImageRelease(glow);
    if (shadow) CGImageRelease(shadow);
}
@end

static BOOL C18Cancelled(C18GlassRequest *request) {
    return atomic_load_explicit(&request->cancelled, memory_order_relaxed);
}

static void C18FreeImageBytes(void *info, const void *bytes, size_t length) {
    (void)info; (void)length;
    free((void *)bytes);
}

/* Ownership of bytes is consumed, on success AND failure. Every rendered pixel
 * has R == G == B (black shade/shadow use RGB=0; white glow uses RGB=A), so on
 * little-endian ARM64 [R,G,B,A] is bit-identical to native GPU BGRA8888
 * (ByteOrder32Little | PremultipliedFirst), avoiding CPU swizzle on upload. */
static CGImageRef C18CreateRGBA(uint8_t *bytes, size_t width, size_t height) {
    if (!bytes) return NULL;
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, bytes,
                                      width * height * 4, C18FreeImageBytes);
    if (!provider) { free(bytes); return NULL; }
    static CGColorSpaceRef space;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); });
    CGImageRef image = NULL;
    if (space) {
#if defined(__LITTLE_ENDIAN__) || (defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__)
        const CGBitmapInfo info = kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst;
#else
        const CGBitmapInfo info = kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast;
#endif
        image = CGImageCreate(width, height, 8, 32, width * 4, space,
                  info, provider, NULL, false, kCGRenderingIntentDefault);
    }
    CGDataProviderRelease(provider);
    return image;
}

static double C18GlowProfile(double depth, BOOL dark) {
    static const double darkValues[] = {53,38,25,10,8,7,6,5,4,4,3,3,2,2,2,1,1};
    static const double lightValues[] = {43,30,17,6,4,3,2,2,1,1};
    const double *values = dark ? darkValues : lightValues;
    const size_t count = dark ? 17 : 10;
    const double p = depth - 0.5;
    if (p >= (double)(count - 1)) return 0.0;
    if (p <= 0.0) return values[0];
    const size_t i = (size_t)p;
    return values[i] + (values[i + 1] - values[i]) * (p - i);
}

/* Final bytes, not approximated depth/profile values. Straight SDF regions
 * repeat these exact inputs along an axis; corners still run the full math. */
typedef struct { uint8_t shade, glow; } C18EdgePixel;
static C18EdgePixel C18EvaluateEdge(C18GlassSDF g, BOOL dark) {
    C18EdgePixel pixel = {0, 0};
    const double d = g.distance, nx = g.normalX, ny = g.normalY;
    if (d > 4 || d < -150) return pixel;
    const double nx2 = nx * nx, ny2 = ny * ny;
    const double side = nx2 * nx2 * nx2;
    const double inside = C18GlassRimCoverage(d, nx, ny);
    const double near = C18GlassRimCoverage(d - 1.4, nx, ny);
    const double far = C18GlassRimCoverage(d - 2.8, nx, ny);
    double a = (near - inside) * (dark ? 0.70 * side : 0.12 + 0.23 * side)
             + (far - near) * (dark ? 0.34 * side : 0.06 + 0.11 * side);
    double level = 0;
    if (inside > 0) {
        const double depth = fmax(-d, 0);
        level = C18GlowProfile(depth / 1.35, dark) * (1.30 * 1.40 * 1.50) * pow(ny2, 0.8) * inside;
        if (ny < 0) {
            const double t = (depth - 33) / 23.5;
            a += 0.016 * exp(-t * t) * ny2 * inside;
        }
        const double t = depth / 45.5;
        a += 0.021 * exp(-t * t) * nx2 * inside;
    }
    pixel.shade = (uint8_t)(C18GlassClamp(a * 1.50, 0, 1) * 255);
    pixel.glow = (uint8_t)C18GlassClamp(level, 0, 255);
    return pixel;
}

typedef struct {
    double qx;
    C18EdgePixel pixel;
    uint8_t ready;
} C18EdgeColumn;

static BOOL C18RenderEdges(C18GlassRequest *request, C18GlassRaster *raster) {
    const C18GlassSpec s = request.spec;
    const size_t count = s.edgeWidth * s.edgeHeight;
    uint8_t *shade = calloc(count, 4), *glow = calloc(count, 4);
    if (!shade || !glow) { free(shade); free(glow); return NO; }
    const double halfW = (s.width - 2 * C18BodyInset) * s.scale / 2;
    const double halfH = (s.height - 2 * C18BodyInset) * s.scale / 2;
    const double r = fmax(s.radius - C18BodyInset, 0) * s.scale;
    const double cx = (C18EdgeMargin + s.width / 2) * s.scale;
    const double cy = (C18EdgeMargin + s.height / 2) * s.scale;
    /* Per-render scratch only: <=64KiB, no global state or cache contention.
     * On allocation failure use the original uncached per-pixel evaluation. */
    C18EdgeColumn *columns = s.edgeWidth <= (64 * 1024) / sizeof(C18EdgeColumn)
                          ? calloc(s.edgeWidth, sizeof(C18EdgeColumn)) : NULL;
    const BOOL useCont = s.continuous && C18GlassShouldUseContinuous(halfW * 2.0, halfH * 2.0, r);
    const double clampedR = C18GlassClamp(r, 0.0, fmin(halfW, halfH));
    const double axisExtent = useCont ? clampedR * C18GlassContinuousExtentRatio : clampedR;
    /* Beyond this depth from all 4 box edges, C18EvaluateEdge is provably {0,0}
     * (glow stops at 22px, shade exp(-(170/45.5)^2) < 1e-6 -> uint8 0). */
    const double deepInteriorCut = 170.0 + 0.30 * clampedR;
    const BOOL exactMirrorX = columns != NULL && (2.0 * cx == (double)s.edgeWidth);
    if (columns) {
        for (size_t x = 0; x < s.edgeWidth; ++x)
            columns[x].qx = fabs(x + 0.5 - cx) - (halfW - axisExtent);
    }
    for (size_t y = 0; y < s.edgeHeight; ++y) {
        if (C18Cancelled(request)) { free(columns); free(shade); free(glow); return NO; }
        const double dyAbs = fabs(y + 0.5 - cy);
        const double qy = dyAbs - (halfH - axisExtent);
        const BOOL yDeep = useCont && (halfH - dyAbs >= deepInteriorCut);
        C18EdgePixel rowPixel = {0, 0};
        BOOL rowReady = NO;
        for (size_t x = 0; x < s.edgeWidth; ++x) {
            if (yDeep && (halfW - fabs(x + 0.5 - cx) >= deepInteriorCut)) {
                continue;
            }
            const unsigned axis = columns ? C18GlassRoundedRectAxis(columns[x].qx, qy) : 0;
            C18EdgePixel pixel;
            if (axis == 1 && columns[x].ready) {
                pixel = columns[x].pixel;
            } else if (axis == 2 && rowReady) {
                pixel = rowPixel;
            } else if (exactMirrorX && s.edgeWidth - 1 - x < x) {
                const size_t mx = s.edgeWidth - 1 - x;
                const size_t mi = (y * s.edgeWidth + mx) * 4;
                pixel.shade = shade[mi + 3];
                pixel.glow = glow[mi + 3];
                if (axis == 1) { columns[x].pixel = pixel; columns[x].ready = 1; }
                if (axis == 2) { rowPixel = pixel; rowReady = YES; }
            } else {
                const C18GlassSDF g = useCont
                    ? C18GlassContinuousRectSDF(x + 0.5 - cx, y + 0.5 - cy, halfW, halfH, r)
                    : C18GlassRoundedRectSDF(x + 0.5 - cx, y + 0.5 - cy, halfW, halfH, r);
                pixel = C18EvaluateEdge(g, s.dark);
                if (axis == 1) { columns[x].pixel = pixel; columns[x].ready = 1; }
                if (axis == 2) { rowPixel = pixel; rowReady = YES; }
            }
            const size_t i = (y * s.edgeWidth + x) * 4;
            shade[i + 3] = pixel.shade;
            glow[i] = glow[i + 1] = glow[i + 2] = glow[i + 3] = pixel.glow;
        }
    }
    free(columns);
    raster->shade = C18CreateRGBA(shade, s.edgeWidth, s.edgeHeight);
    raster->glow = C18CreateRGBA(glow, s.edgeWidth, s.edgeHeight);
    return raster->shade && raster->glow;
}

/* Analytic horizontal Gaussian integral of each rounded-rectangle scanline,
 * followed by a bounded vertical Gaussian convolution. No height^2 matrices.
 * Shadow geometry is the OUTER contour, at 2x just like the reference.
 * sigma=2.8pt, downward offset=8.03pt, peak opacity=0.012. */
static BOOL C18RenderShadow(C18GlassRequest *request, C18GlassRaster *raster) {
    const C18GlassSpec s = request.spec;
    const double scale = s.shadowScale, sigma = 3.6 * scale, offset = 8.03 * scale;
    const double spread = sigma * sqrt(2.0), left = C18ShadowMargin * scale;
    const double top = C18ShadowMargin * scale + offset;
    const double r = s.radius * scale, shapeH = s.height * scale;
    const BOOL useCont = s.continuous && C18GlassShouldUseContinuous(s.width * scale, shapeH, r);
    const double cornerExtent = useCont ? r * C18GlassContinuousExtentRatio : r;
    const size_t rows = (size_t)ceil(shapeH);
    const size_t width = s.shadowWidth, height = s.shadowHeight;
    float *horizontal = calloc(rows * width, sizeof(float));
    uint8_t *bytes = calloc(width * height, 4);
    if (!horizontal || !bytes) { free(horizontal); free(bytes); return NO; }
    enum { C18ShadowStackMax = 2048 };
    double rowDy[C18ShadowStackMax];
    uint8_t rowValid[C18ShadowStackMax];
    const BOOL canTrackSym = rows <= C18ShadowStackMax;
    size_t firstFlat = rows, lastFlat = rows;
    for (size_t row = 0; row < rows; ++row) {
        if (C18Cancelled(request)) { free(horizontal); free(bytes); return NO; }
        const double py = row + 0.5;
        if (py >= shapeH) {
            if (canTrackSym) rowValid[row] = 0;
            continue;
        }
        const double dy = fmax(fabs(py - shapeH / 2) - (shapeH / 2 - cornerExtent), 0);
        if (canTrackSym) { rowDy[row] = dy; rowValid[row] = 1; }
        if (dy == 0.0) {
            lastFlat = row;
            if (firstFlat != rows) {
                /* Exact same start/end, erfc arguments and float rounding. */
                __builtin_memcpy(horizontal + row * width, horizontal + firstFlat * width,
                       width * sizeof(float));
                continue;
            }
            firstFlat = row;
        } else if (canTrackSym && row >= rows / 2) {
            const size_t mirror = rows - 1 - row;
            if (mirror < row && rowValid[mirror] && rowDy[mirror] == dy) {
                __builtin_memcpy(horizontal + row * width, horizontal + mirror * width,
                       width * sizeof(float));
                continue;
            }
        }
        double start, end;
        if (useCont) {
            const double inset = C18GlassContinuousCornerInset(cornerExtent - dy, r);
            start = left + inset;
            end = left + s.width * scale - inset;
        } else {
            const double half = sqrt(fmax(r * r - dy * dy, 0));
            start = left + r - half;
            end = left + s.width * scale - r + half;
        }
        for (size_t x = 0; x < width; ++x) {
            const double px = x + 0.5;
            horizontal[row * width + x] = (float)(0.5 *
                           (erfc((px - end) / spread) - erfc((px - start) / spread)));
        }
    }
    /* Four-sigma truncation; preserves the original normalization, not an
     * artificial max-alpha renormalization. Missing tails are <0.0064%. */
    const int reach = (int)ceil(4 * sigma) + 1;
    const int topInteger = (int)floor(top);
    const double fraction = top - topInteger;
    double weights[65] = {0}; /* 2*24+1 at fixed sigma; explicitly bounded. */
    if (2 * reach + 1 > 65) { free(horizontal); free(bytes); return NO; }
    for (int k = -reach; k <= reach; ++k) {
        const double t = (k - fraction) / sigma;
        weights[k + reach] = exp(-0.5 * t * t) / (sigma * sqrt(2 * acos(-1.0)));
    }
    double acc[C18ShadowStackMax];
    const BOOL useRowAcc = width <= C18ShadowStackMax;
    size_t flatOutput = height;
    for (size_t y = 0; y < height; ++y) {
        if (C18Cancelled(request)) { free(horizontal); free(bytes); return NO; }
        const int middle = (int)y - topInteger;
        /* Reuse only when EVERY original k sample is the identical flat row.
         * Partial kernels and rounded caps retain the original summation order. */
        const BOOL flat = firstFlat < rows && middle - reach >= (int)firstFlat &&
                          middle + reach <= (int)lastFlat;
        if (flat && flatOutput != height) {
            __builtin_memcpy(bytes + y * width * 4, bytes + flatOutput * width * 4, width * 4);
            continue;
        }
        if (flat) flatOutput = y;
        const int kMin = middle - (int)rows + 1 > -reach ? middle - (int)rows + 1 : -reach;
        const int kMax = middle < reach ? middle : reach;
        if (kMin > kMax) continue;
        if (useRowAcc) {
            __builtin_memset(acc, 0, width * sizeof(double));
            for (int k = kMin; k <= kMax; ++k) {
                const float *src = horizontal + (size_t)(middle - k) * width;
                const double w = weights[k + reach];
                for (size_t x = 0; x < width; ++x) acc[x] += src[x] * w;
            }
            uint8_t *dst = bytes + y * width * 4;
            for (size_t x = 0; x < width; ++x)
                dst[x * 4 + 3] = (uint8_t)(C18GlassClamp(acc[x] * (0.012 * 1.50), 0, 1) * 255 + 0.5);
        } else {
            for (size_t x = 0; x < width; ++x) {
                double coverage = 0;
                for (int k = kMin; k <= kMax; ++k) {
                    const int row = middle - k;
                    coverage += horizontal[(size_t)row * width + x] * weights[k + reach];
                }
                bytes[(y * width + x) * 4 + 3] = (uint8_t)
                           (C18GlassClamp(coverage * (0.012 * 1.50), 0, 1) * 255 + 0.5);
            }
        }
    }
    free(horizontal);
    raster->shadow = C18CreateRGBA(bytes, width, height);
    return raster->shadow != NULL;
}

static dispatch_queue_t C18RasterQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("cc18.glass.rasters", DISPATCH_QUEUE_SERIAL);
        dispatch_set_target_queue(queue,
                    dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    });
    return queue;
}

/* Only the serial raster queue and synchronous lookup access this strict,
 * cost-accounted LRU. Live views also own their installed images; 48MiB caps
 * the GLOBAL CACHE, not the total number of caller-created visible views. */
static os_unfair_lock C18CacheLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, C18GlassRaster *> *C18CacheMap;
static NSMutableArray<NSString *> *C18CacheOrder;
static NSUInteger C18CacheCost;

static C18GlassRaster *C18LookupCachedRaster(NSString *key) {
    if (!key) return nil;
    os_unfair_lock_lock(&C18CacheLock);
    C18GlassRaster *raster = C18CacheMap[key];
    if (raster) {
        [C18CacheOrder removeObject:key];
        [C18CacheOrder addObject:key];
    }
    os_unfair_lock_unlock(&C18CacheLock);
    return raster;
}

static C18GlassRaster *C18CachedRaster(C18GlassRequest *request) {
    if (C18Cancelled(request)) return nil;
    C18GlassRaster *raster = C18LookupCachedRaster(request.key);
    if (raster) return raster;
    raster = [C18GlassRaster new];
    if (!C18RenderEdges(request, raster) || !C18RenderShadow(request, raster) ||
        C18Cancelled(request)) return nil;
    const C18GlassSpec s = request.spec;
    raster.cost = (s.edgeWidth * s.edgeHeight * 2 +
                   s.shadowWidth * s.shadowHeight) * 4;
    os_unfair_lock_lock(&C18CacheLock);
    if (!C18CacheMap) {
        C18CacheMap = [NSMutableDictionary dictionary];
        C18CacheOrder = [NSMutableArray array];
    }
    C18GlassRaster *existing = C18CacheMap[request.key];
    if (existing) {
        [C18CacheOrder removeObject:request.key];
        [C18CacheOrder addObject:request.key];
        os_unfair_lock_unlock(&C18CacheLock);
        return existing;
    }
    while (C18CacheOrder.count && (C18CacheOrder.count >= C18CacheEntries ||
                                   C18CacheCost + raster.cost > C18CacheLimit)) {
        NSString *oldest = C18CacheOrder.firstObject;
        C18CacheCost -= C18CacheMap[oldest].cost;
        [C18CacheMap removeObjectForKey:oldest];
        [C18CacheOrder removeObjectAtIndex:0];
    }
    if (raster.cost <= C18CacheLimit) {
        C18CacheMap[request.key] = raster;
        [C18CacheOrder addObject:request.key];
        C18CacheCost += raster.cost;
    }
    os_unfair_lock_unlock(&C18CacheLock);
    return raster;
}

/* Validation precedes every conversion to size_t and every allocation. */
static BOOL C18MakeSpec(CGSize size, CGFloat radius, CGFloat scale, BOOL dark,
                        C18GlassSpec *outSpec) {
    if (!isfinite(size.width) || !isfinite(size.height) ||
        !isfinite(scale) || scale < 1 || scale > 4 ||
        size.width <= 2 * C18BodyInset || size.height <= 2 * C18BodyInset ||
        size.width > 2048 || size.height > 2048) return NO;
    const double w=size.width, h=size.height;
    scale=C18GlassRasterScale(w,h,C18EdgeMargin,scale,C18MaxDimension,C18MaxPixels);
    const double shadowScale=C18GlassRasterScale(w,h,C18ShadowMargin,2,C18MaxDimension,C18MaxPixels);
    if (!(scale>0) || !(shadowScale>0)) return NO;
    if (w <= 2 * C18BodyInset || h <= 2 * C18BodyInset) return NO;
    const double maxR = fmin(w, h) / 2;
    const double r = fmin(fmax(radius, 0), maxR);
    const double ew = ceil((w + C18EdgeMargin * 2) * scale);
    const double eh = ceil((h + C18EdgeMargin * 2) * scale);
    const double sw = ceil((w + C18ShadowMargin * 2) * shadowScale);
    const double sh = ceil((h + C18ShadowMargin * 2) * shadowScale);
    if (ew > C18MaxDimension || eh > C18MaxDimension ||
        sw > C18MaxDimension || sh > C18MaxDimension ||
        ew * eh > C18MaxPixels || sw * sh > C18MaxPixels) return NO;
    *outSpec = (C18GlassSpec){ w, h, r, scale, shadowScale,
                              (size_t)ew, (size_t)eh, (size_t)sw, (size_t)sh, dark,
                              NO };
    return YES;
}

static NSString *C18SpecKey(C18GlassSpec s) {
    /* 1/1024-pt quantization (<0.003 physical px) collapses IEEE-754 grid
     * subtraction jitter between identical sibling tiles and avoids slow %.17g. */
    return [NSString stringWithFormat:@"%lld/%lld/%lld/%lld/%lld/%d/%d",
                       (long long)llround((double)s.width * 1024.0),
                       (long long)llround((double)s.height * 1024.0),
                       (long long)llround((double)s.radius * 1024.0),
                       (long long)llround((double)s.scale * 1024.0),
                       (long long)llround((double)s.shadowScale * 1024.0),
                       (int)s.dark, (int)s.continuous];
}

@interface C18GlassView () {
    UIVisualEffectView *_material;
    CALayer *_gaussianLayer;
    CALayer *_neutralTintLayer, *_warmTintLayer, *_shadowLayer, *_shadeLayer, *_glowLayer;
    CAShapeLayer *_resizeRim, *_resizeShadow;
    C18GlassRequest *_activeRequest;
    C18GlassRaster *_installedRaster;
    C18GlassSpec _desiredSpec, _installedSpec;
    CGRect _installedBounds;
    NSString *_desiredKey, *_installedKey, *_attemptedKey, *_glassBackdropGroupName;
    NSMutableSet<NSString *> *_nativeClockKeys;
    NSHashTable<CALayer *> *_nativeClockSublayers;
    CFAbsoluteTime _lastChange;
    BOOL _flushScheduled, _glassContinuousCorners, _followingTransition, _installedCompact;
}
@property(nonatomic, readwrite) BOOL ready;
- (void)c18Setup;
- (void)c18ApplyBackdropGroupName;
- (void)c18Revoke;
- (void)c18SetReady:(BOOL)ready;
- (void)c18RefreshGeometry;
- (void)c18ScheduleImmediate:(BOOL)immediate;
- (void)c18FlushNow:(BOOL)immediate;
- (void)c18Preview:(C18GlassSpec)spec;
- (void)c18RetargetRaster:(C18GlassSpec)spec;
- (BOOL)c18InstallCompact:(C18GlassSpec)spec key:(NSString *)key;
- (void)c18LayoutTints:(CGRect)body radius:(CGFloat)radius;
- (void)c18Schedule;
- (void)c18Flush;
- (void)c18Install:(C18GlassRaster *)raster spec:(C18GlassSpec)spec key:(NSString *)key;
@end

@implementation C18GlassView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) [self c18Setup];
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super initWithCoder:coder])) [self c18Setup];
    return self;
}

- (void)c18Setup {
    _glassCornerRadius = CGFLOAT_MAX;
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.userInteractionEnabled = NO;
    /* Outward rims/shadow stay unclipped. Never change the host's geometry. */
    self.clipsToBounds = NO;
    _shadowLayer = [CALayer layer];
    _shadeLayer = [CALayer layer];
    _glowLayer = [CALayer layer];
    NSDictionary *actions = @{ @"bounds": NSNull.null, @"position": NSNull.null,
        @"contents": NSNull.null, @"hidden": NSNull.null,
        @"cornerRadius": NSNull.null, @"contentsScale": NSNull.null };
    for (CALayer *layer in @[_shadowLayer, _shadeLayer, _glowLayer]) {
        layer.actions = actions;
        layer.hidden = YES;
    }
    [self.layer addSublayer:_shadowLayer];
    UIBlurEffect *effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleLight];
    _material = [[UIVisualEffectView alloc] initWithEffect:effect];
    _material.userInteractionEnabled = NO;
    _material.clipsToBounds = YES;
    _material.layer.cornerCurve = kCACornerCurveCircular;
    _material.hidden = YES;
    [self addSubview:_material];
    // Additional transparent backdrop only: no extra white tint and no capture
    // of the module's labels, glyphs or value fill above this glass plate.
    _gaussianLayer=C18CreateGaussianBackdrop();
    if (_gaussianLayer) [self.layer insertSublayer:_gaussianLayer above:_material.layer];
    _neutralTintLayer=[CALayer layer];
    _neutralTintLayer.backgroundColor=[UIColor colorWithWhite:0.40 alpha:0.30].CGColor;
    _neutralTintLayer.hidden=YES;
    [self.layer addSublayer:_neutralTintLayer];
    _warmTintLayer=[CALayer layer];
    _warmTintLayer.backgroundColor=[UIColor colorWithRed:0.46 green:0.44 blue:0.41 alpha:0.10].CGColor;
    _warmTintLayer.hidden=YES;
    [self.layer addSublayer:_warmTintLayer];
    _resizeShadow=[CAShapeLayer layer];
    _resizeShadow.fillColor=UIColor.blackColor.CGColor;
    _resizeShadow.opacity=0.012 * 1.50;
    _resizeShadow.shadowOpacity=1;
    _resizeShadow.shadowRadius=3.6;
    _resizeShadow.shadowOffset=CGSizeMake(0,8.03);
    _resizeShadow.hidden=YES;
    [self.layer insertSublayer:_resizeShadow below:_material.layer];
    _resizeRim=[CAShapeLayer layer];
    _resizeRim.fillColor=UIColor.clearColor.CGColor;
    _resizeRim.lineWidth=1;
    _resizeRim.hidden=YES;
    [self.layer addSublayer:_resizeRim];
    [self.layer addSublayer:_shadeLayer];
    [self.layer addSublayer:_glowLayer];
    /* Same additive glow composition as the upstream renderer. */
    _glowLayer.compositingFilter = @"plusL";
}

/* Remains noninteractive even if an owner accidentally enables interaction. */
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)point; (void)event;
    return NO;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    (void)point; (void)event;
    return nil;
}

- (void)setGlassCornerRadius:(CGFloat)radius {
    radius = isfinite(radius) ? MAX(radius, 0) : CGFLOAT_MAX;
    if (_glassCornerRadius == radius) return;
    _glassCornerRadius = radius;
    [self c18RefreshGeometry];
    [self setNeedsLayout];
}

- (BOOL)glassContinuousCorners { return _glassContinuousCorners; }
- (void)setGlassContinuousCorners:(BOOL)continuous {
    if (_glassContinuousCorners==continuous) return;
    _glassContinuousCorners=continuous;
    [self c18RefreshGeometry];
    [self setNeedsLayout];
}

- (NSString *)glassBackdropGroupName { return _glassBackdropGroupName; }
- (void)setGlassBackdropGroupName:(NSString *)groupName {
    if (_glassBackdropGroupName == groupName ||
        [_glassBackdropGroupName isEqualToString:groupName]) return;
    _glassBackdropGroupName = [groupName copy];
    [self c18ApplyBackdropGroupName];
}

- (void)c18ApplyBackdropGroupName {
    if (!_material) return;
    static BOOL checked, supported;
    static SEL setGroupSel;
    if (!checked) {
        checked = YES;
        setGroupSel = sel_registerName("_setGroupName:");
        Method m = class_getInstanceMethod(object_getClass(_material), setGroupSel);
        if (m && method_getNumberOfArguments(m) == 3) {
            char ret[16] = {0}, arg[16] = {0};
            method_getReturnType(m, ret, sizeof(ret));
            method_getArgumentType(m, 2, arg, sizeof(arg));
            supported = (ret[0] == 'v' && arg[0] == '@');
        }
    }
    if (supported) {
        ((void(*)(id, SEL, id))objc_msgSend)(_material, setGroupSel, _glassBackdropGroupName);
    }
}

- (void)setHidden:(BOOL)hidden {
    const BOOL old = self.hidden;
    [super setHidden:hidden];
    if (old != hidden) {
        C18SetGaussianBackdropEnabled(_gaussianLayer, !hidden && !_gaussianLayer.hidden);
    }
}

- (void)followTransitionBounds:(CGRect)bounds radius:(CGFloat)radius {
    C18GlassSpec spec;
    CGFloat scale=MAX(self.window.screen.scale,1);
    BOOL dark=self.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark;
    if (!self.window || !C18MakeSpec(bounds.size,radius,scale,dark,&spec)) return;
    spec.continuous=_glassContinuousCorners && C18GlassShouldUseContinuous(spec.width,spec.height,spec.radius);
    if (!_followingTransition) {
        _followingTransition=YES;
        if (_activeRequest) {
            atomic_store_explicit(&_activeRequest->cancelled, true, memory_order_relaxed);
            _activeRequest=nil;
        }
        _desiredKey=nil; _attemptedKey=nil;
    }
    _glassCornerRadius=spec.radius;
    if (!CGRectEqualToRect(self.bounds,bounds)) [super setBounds:bounds];
    NSString *key=C18SpecKey(spec);
    _desiredSpec=spec;
    _desiredKey=key;
    // Repeated display samples at the same radius/size must not replace an
    // image or re-run the renderer. The body still follows bounds.origin.
    if (_installedRaster && [_installedKey isEqualToString:key]) {
        if (_installedCompact) [self c18RetargetRaster:spec];
        else [self c18Install:_installedRaster spec:spec key:key];
        return;
    }
    C18GlassRaster *cached=C18LookupCachedRaster(key);
    if (cached) { [self c18Install:cached spec:spec key:key]; return; }
    // When radius/scale/theme match the active raster (e.g. bounds-only resize
    // or spring tail), pure GPU 9-slice retarget avoids all CPU raster work.
    if (_installedRaster && _installedSpec.dark==spec.dark && _installedSpec.continuous==spec.continuous &&
        _installedSpec.scale==spec.scale &&
        _installedSpec.shadowScale==spec.shadowScale && fabs(_installedSpec.radius-spec.radius)<0.5) {
        [self c18RetargetRaster:spec];
        [self c18SetReady:YES];
        return;
    }
    // The old implementation stretched the last bitmap with its old radius,
    // then snapped back to a different contour when the final raster arrived.
    // Build a bounded sprite with the CURRENT radius, preserving optical scale.
    if ([self c18InstallCompact:spec key:key]) return;
    // Allocation failure: keep the last composite, never hide its real effects.
    if (_installedRaster) [self c18RetargetRaster:spec];
    else [self c18Preview:spec];
    [self c18SetReady:YES];
}
- (void)endTransitionGeometry {
    if (!_followingTransition) return;
    _followingTransition=NO;
    if (_activeRequest) {
        atomic_store_explicit(&_activeRequest->cancelled, true, memory_order_relaxed);
        _activeRequest=nil;
    }
    // Do not hand off to the weaker vector preview at the final size.
    // Force the final raster now; keep the full composite until it arrives.
    _attemptedKey=nil;
    [self c18RefreshGeometry];
    if (![_installedKey isEqualToString:_desiredKey]) [self c18ScheduleImmediate:YES];
    [self setNeedsLayout];
}

- (void)setBounds:(CGRect)bounds {
    const CGRect old = self.bounds;
    [super setBounds:bounds];
    if (_material && !CGRectEqualToRect(old, self.bounds)) [self c18RefreshGeometry];
}

- (void)setFrame:(CGRect)frame {
    const CGRect old = self.bounds;
    [super setFrame:frame];
    if (_material && !CGRectEqualToRect(old, self.bounds)) [self c18RefreshGeometry];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self c18RefreshGeometry];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) {
        // UIKit may temporarily detach a module during expand/collapse or edit
        // transitions. Keep the last complete Light/rim/shadow composite.
        if (_activeRequest)
            atomic_store_explicit(&_activeRequest->cancelled, true, memory_order_relaxed);
        return;
    }
    if (![_installedKey isEqualToString:_desiredKey]) _attemptedKey = nil;
    [self c18RefreshGeometry];
    [self setNeedsLayout];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self c18RefreshGeometry];
}

- (void)c18SetReady:(BOOL)ready {
    if (_ready == ready) return;
    self.ready = ready;
    if (self.readinessChanged) self.readinessChanged(self);
}

- (void)c18Revoke {
    /* Publish not-ready before releasing any component. Does not touch any
     * superview/background. The owner checks ready to retain its fallback. */
    [self c18SetReady:NO];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _material.hidden = YES;
    _gaussianLayer.hidden = YES;
    C18SetGaussianBackdropEnabled(_gaussianLayer, NO);
    _neutralTintLayer.hidden=YES;
    _warmTintLayer.hidden=YES;
    _resizeRim.hidden=_resizeShadow.hidden=YES;
    _resizeRim.path=NULL;
    _resizeShadow.path=NULL;
    _resizeShadow.shadowPath=NULL;
    for (CALayer *layer in @[_shadowLayer, _shadeLayer, _glowLayer]) {
        layer.hidden = YES;
        layer.contents = nil;
    }
    [CATransaction commit];
    _installedRaster = nil;
    _installedKey = nil;
    _installedSpec = (C18GlassSpec){0};
    _installedBounds = CGRectNull;
}

- (void)c18RefreshGeometry {
    if (!_material || _followingTransition) return;
    CGFloat scale = self.window.screen.scale;
    if (scale <= 0) scale = self.traitCollection.displayScale;
    if (scale <= 0) scale = UIScreen.mainScreen.scale;
    C18GlassSpec spec;
    const BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    if (!self.window || !C18MakeSpec(self.bounds.size, _glassCornerRadius, scale, dark, &spec)) {
        if (_activeRequest)
            atomic_store_explicit(&_activeRequest->cancelled, true, memory_order_relaxed);
        _desiredKey = nil;
        _attemptedKey = nil;
        // Hold the last valid Light + rim + shadow composite through transient
        // zero/invalid bounds generated by the native resize animator.
        if (self.window || !_ready) [self c18Revoke];
        return;
    }
    spec.continuous = _glassContinuousCorners &&
                      C18GlassShouldUseContinuous(spec.width, spec.height, spec.radius);
    // Fast steady-state return: avoid NSString formatting, CATransaction, and
    // redundant CALayer writes when exact geometry, scale and theme match.
    if (_installedRaster && !_installedCompact && _ready &&
        CGRectEqualToRect(self.bounds, _installedBounds) &&
        _installedSpec.width == spec.width && _installedSpec.height == spec.height &&
        _installedSpec.radius == spec.radius && _installedSpec.scale == spec.scale &&
        _installedSpec.shadowScale == spec.shadowScale && _installedSpec.dark == spec.dark &&
        _installedSpec.continuous == spec.continuous &&
        _material.superview == self && !_material.hidden && !_shadeLayer.hidden &&
        !_activeRequest) {
        return;
    }
    NSString *key = C18SpecKey(spec);
    _desiredSpec = spec;
    if (![_desiredKey isEqualToString:key]) {
        _desiredKey = key;
        _attemptedKey = nil;
        _lastChange = CFAbsoluteTimeGetCurrent();
        if (_activeRequest)
            atomic_store_explicit(&_activeRequest->cancelled, true, memory_order_relaxed);
    }
    if ([_installedKey isEqualToString:key] && _installedRaster) {
        /* Bounds-origin/position changes reuse the same pixels. */
        if (_installedCompact) [self c18RetargetRaster:spec];
        else [self c18Install:_installedRaster spec:spec key:key];
        return;
    }
    C18GlassRaster *cached = C18LookupCachedRaster(key);
    if (cached) {
        [self c18Install:cached spec:spec key:key];
        return;
    }
    BOOL sameGeometry = _installedRaster &&
        fabs(_installedSpec.width - spec.width) < 0.01 &&
        fabs(_installedSpec.height - spec.height) < 0.01 &&
        fabs(_installedSpec.radius - spec.radius) < 0.01 &&
        _installedSpec.continuous == spec.continuous &&
        _installedSpec.scale == spec.scale;
    if (_installedRaster) [self c18RetargetRaster:spec];
    else [self c18Preview:spec];
    [self c18SetReady:YES];
    [self c18ScheduleImmediate:(!_installedRaster || sameGeometry)];
}

// The global LRU is lock-protected. Render only the small optical sprite on
// an active transition, without blocking the main thread when a live raster is
// already on screen. No lower sampling scale or weaker vector glow/shadow is substituted.
- (BOOL)c18InstallCompact:(C18GlassSpec)target key:(NSString *)key {
    C18GlassSpec source=target;
    const double capR=C18GlassContinuousCapRadius(target.radius,target.continuous);
    source.width=C18GlassCompactExtent(target.width,capR,target.scale,target.shadowScale);
    source.height=C18GlassCompactExtent(target.height,capR,target.scale,target.shadowScale);
    source.edgeWidth=(size_t)ceil((source.width+2*C18EdgeMargin)*source.scale);
    source.edgeHeight=(size_t)ceil((source.height+2*C18EdgeMargin)*source.scale);
    source.shadowWidth=(size_t)ceil((source.width+2*C18ShadowMargin)*source.shadowScale);
    source.shadowHeight=(size_t)ceil((source.height+2*C18ShadowMargin)*source.shadowScale);
    C18GlassRequest *request=[C18GlassRequest new];
    request.spec=source; request.key=C18SpecKey(source);
    C18GlassRaster *raster=C18LookupCachedRaster(request.key);
    if (!raster && _installedRaster) {
        [self c18RetargetRaster:target];
        [self c18SetReady:YES];
        if (![_activeRequest.key isEqualToString:request.key]) {
            if (_activeRequest)
                atomic_store_explicit(&_activeRequest->cancelled, true, memory_order_relaxed);
            _activeRequest=request;
            __weak C18GlassView *weakSelf=self;
            dispatch_async(C18RasterQueue(), ^{
                @autoreleasepool {
                    C18GlassRaster *built=C18CachedRaster(request);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        C18GlassView *view=weakSelf;
                        if (!view || view->_activeRequest!=request) return;
                        view->_activeRequest=nil;
                        if (C18Cancelled(request) || !built || !view.window || !view->_followingTransition) return;
                        C18GlassSpec currentTarget=view->_desiredSpec;
                        NSString *currentKey=view->_desiredKey;
                        [CATransaction begin]; [CATransaction setDisableActions:YES];
                        view->_desiredKey=request.key;
                        [view c18Install:built spec:request.spec key:request.key];
                        view->_desiredKey=currentKey; view->_desiredSpec=currentTarget;
                        view->_installedCompact=YES; view->_installedKey=currentKey;
                        [view c18RetargetRaster:currentTarget];
                        [CATransaction commit];
                    });
                }
            });
        }
        return YES;
    }
    if (!raster) raster=C18CachedRaster(request);
    if (!raster) return NO;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    _desiredKey=request.key;
    [self c18Install:raster spec:source key:request.key];
    _desiredKey=key; _desiredSpec=target;
    _installedCompact=YES; _installedKey=key;
    [self c18RetargetRaster:target];
    [CATransaction commit];
    return YES;
}

- (void)c18LayoutTints:(CGRect)body radius:(CGFloat)radius {
    const CALayerCornerCurve curve = _desiredSpec.continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
    C18LayoutGaussianBackdrop(_gaussianLayer,body,radius);
    if (_gaussianLayer && _gaussianLayer.cornerCurve!=curve) _gaussianLayer.cornerCurve=curve;
    CALayer *tints[2]={_neutralTintLayer,_warmTintLayer};
    for (NSUInteger i=0;i<2;i++) {
        CALayer *layer=tints[i];
        if (!CGRectEqualToRect(layer.frame,body)) layer.frame=body;
        if (layer.cornerRadius!=radius) layer.cornerRadius=radius;
        if (layer.cornerCurve!=curve) layer.cornerCurve=curve;
        if (!layer.masksToBounds) layer.masksToBounds=YES;
        if (layer.hidden) layer.hidden=NO;
    }
}

/* Reuse all three effects through resize AND final-raster preparation.
 * Nine-slice only the central region, not the entire bitmap: straight rim
 * thickness and shadow falloff no longer pulse with the animation scale. */
- (void)c18RetargetRaster:(C18GlassSpec)s {
    C18GlassSpec old=_installedSpec;
    CGPoint origin=self.bounds.origin;
    CGRect body=CGRectMake(origin.x+C18BodyInset,origin.y+C18BodyInset,
                          s.width-2*C18BodyInset,s.height-2*C18BodyInset);
    const CGFloat innerRadius=MAX(s.radius-C18BodyInset,0);
    const CALayerCornerCurve curve=s.continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!CGRectEqualToRect(_material.frame,body)) _material.frame=body;
    if (fabs(_material.layer.cornerRadius-innerRadius)>1e-4) _material.layer.cornerRadius=innerRadius;
    if (_material.layer.cornerCurve!=curve) _material.layer.cornerCurve=curve;
    if (_material.hidden) _material.hidden=NO;
    [self c18LayoutTints:body radius:_material.layer.cornerRadius];
    const double capRadius=C18GlassContinuousCapRadius(old.radius,old.continuous);
    double x=C18GlassStretchInset(old.width,capRadius,C18EdgeMargin,old.scale);
    double y=C18GlassStretchInset(old.height,capRadius,C18EdgeMargin,old.scale);
    CGRect edgeCenter=CGRectMake(x,y,1-2*x,1-2*y);
    if (!CGRectEqualToRect(_shadeLayer.contentsCenter,edgeCenter)) _shadeLayer.contentsCenter=edgeCenter;
    if (!CGRectEqualToRect(_glowLayer.contentsCenter,edgeCenter)) _glowLayer.contentsCenter=edgeCenter;
    CGRect edges=CGRectMake(origin.x-C18EdgeMargin,origin.y-C18EdgeMargin,
                           s.width+2*C18EdgeMargin,s.height+2*C18EdgeMargin);
    if (!CGRectEqualToRect(_shadeLayer.frame,edges)) _shadeLayer.frame=edges;
    if (!CGRectEqualToRect(_glowLayer.frame,edges)) _glowLayer.frame=edges;
    x=MIN((capRadius+12+C18ShadowMargin)/(old.width+2*C18ShadowMargin),
          0.5-0.5/MAX(old.shadowWidth,1));
    y=MIN((capRadius+12+C18ShadowMargin)/(old.height+2*C18ShadowMargin),
          0.5-0.5/MAX(old.shadowHeight,1));
    CGRect shadowCenter=CGRectMake(x,y,1-2*x,1-2*y);
    if (!CGRectEqualToRect(_shadowLayer.contentsCenter,shadowCenter)) _shadowLayer.contentsCenter=shadowCenter;
    CGRect shadowFrame=CGRectMake(origin.x-C18ShadowMargin,origin.y-C18ShadowMargin,
                                  s.width+2*C18ShadowMargin,s.height+2*C18ShadowMargin);
    if (!CGRectEqualToRect(_shadowLayer.frame,shadowFrame)) _shadowLayer.frame=shadowFrame;
    if (!_resizeRim.hidden || !_resizeShadow.hidden) _resizeRim.hidden=_resizeShadow.hidden=YES;
    if (_shadowLayer.hidden || _shadeLayer.hidden || _glowLayer.hidden)
        _shadowLayer.hidden=_shadeLayer.hidden=_glowLayer.hidden=NO;
    [CATransaction commit];
}

/* First-ever mount only: preserve native fallback until a raster is ready. */
- (void)c18Preview:(C18GlassSpec)s {
    const CGRect outer=self.bounds;
    const CGRect body=CGRectMake(outer.origin.x+C18BodyInset,outer.origin.y+C18BodyInset,
                              s.width-2*C18BodyInset,s.height-2*C18BodyInset);
    const CGFloat innerRadius=MAX(s.radius-C18BodyInset,0);
    const CALayerCornerCurve curve=s.continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _material.frame=body;
    _material.layer.cornerRadius=innerRadius;
    _material.layer.cornerCurve=curve;
    _material.hidden=NO;
    [self c18LayoutTints:body radius:innerRadius];
    _shadowLayer.hidden=_shadeLayer.hidden=_glowLayer.hidden=YES;
    _resizeShadow.frame=self.layer.bounds;
    _resizeRim.frame=self.layer.bounds;
    CGRect contour=(CGRect){CGPointZero,outer.size};
    CGFloat outerR=MIN(s.radius, MIN(contour.size.width, contour.size.height) * 0.5);
    CGRect innerRect=CGRectInset(contour,C18BodyInset,C18BodyInset);
    CGFloat innerR=MIN(innerRadius, MIN(innerRect.size.width, innerRect.size.height) * 0.5);
    if (s.continuous) {
        UIBezierPath *outerBezier=[UIBezierPath bezierPathWithRoundedRect:contour cornerRadius:outerR];
        UIBezierPath *innerBezier=[UIBezierPath bezierPathWithRoundedRect:innerRect cornerRadius:innerR];
        _resizeShadow.path=outerBezier.CGPath;
        _resizeShadow.shadowPath=outerBezier.CGPath;
        _resizeRim.path=innerBezier.CGPath;
    } else {
        CGPathRef outerPath=CGPathCreateWithRoundedRect(contour, outerR, outerR, NULL);
        CGPathRef innerPath=CGPathCreateWithRoundedRect(innerRect, innerR, innerR, NULL);
        _resizeShadow.path=outerPath;
        _resizeShadow.shadowPath=outerPath;
        _resizeRim.path=innerPath;
        CGPathRelease(outerPath);
        CGPathRelease(innerPath);
    }
    _resizeRim.strokeColor=[UIColor colorWithWhite:1 alpha:s.dark ? 0.27 : 0.21].CGColor;
    _resizeRim.hidden=_resizeShadow.hidden=NO;
    [CATransaction commit];
}

/* Trailing-edge debounce during resize; immediate for initial mount and dark-mode switches. */
- (void)c18Schedule {
    [self c18ScheduleImmediate:NO];
}

- (void)c18ScheduleImmediate:(BOOL)immediate {
    if (_flushScheduled || _activeRequest || !_desiredKey || !self.window ||
        [_attemptedKey isEqualToString:_desiredKey]) return;
    if (immediate) {
        [self c18FlushNow:YES];
        return;
    }
    _flushScheduled = YES;
    const double delay = MAX(0, 0.12 - (CFAbsoluteTimeGetCurrent() - _lastChange));
    __weak C18GlassView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        C18GlassView *view = weakSelf;
        if (!view) return;
        view->_flushScheduled = NO;
        [view c18FlushNow:NO];
    });
}

- (void)c18Flush {
    [self c18FlushNow:NO];
}

- (void)c18FlushNow:(BOOL)immediate {
    if (!self.window || !_desiredKey || _activeRequest ||
        [_attemptedKey isEqualToString:_desiredKey]) return;
    if (!immediate && CFAbsoluteTimeGetCurrent() - _lastChange < 0.12) {
        [self c18ScheduleImmediate:NO];
        return;
    }
    C18GlassRequest *request = [C18GlassRequest new];
    request.spec = _desiredSpec;
    request.key = _desiredKey;
    _attemptedKey = request.key;
    _activeRequest = request;
    __weak C18GlassView *weakSelf = self;
    dispatch_async(C18RasterQueue(), ^{
        @autoreleasepool {
            C18GlassRaster *raster = C18CachedRaster(request);
            dispatch_async(dispatch_get_main_queue(), ^{
                C18GlassView *view = weakSelf;
                if (!view || view->_activeRequest != request) return;
                view->_activeRequest = nil;
                const BOOL cancelled = C18Cancelled(request);
                if ((cancelled || !view.window) && [view->_attemptedKey isEqualToString:request.key])
                    view->_attemptedKey = nil;
                if (!cancelled && raster && view.window &&
                    [view->_desiredKey isEqualToString:request.key]) {
                    [view c18Install:raster spec:request.spec key:request.key];
                } else if (!cancelled && !raster && [view->_desiredKey isEqualToString:request.key]) {
                    [view c18Revoke];
                }
                /* Allocation failure returns to the native material. */
                [view c18ScheduleImmediate:NO];
            });
        }
    });
}

- (void)c18Install:(C18GlassRaster *)raster spec:(C18GlassSpec)s key:(NSString *)key {
    if (!raster || !raster->shade || !raster->glow || !raster->shadow ||
        !_material || !_material.effect || _material.superview != self ||
        _shadowLayer.superlayer != self.layer || _shadeLayer.superlayer != self.layer ||
        _glowLayer.superlayer != self.layer || !self.window ||
        ![_desiredKey isEqualToString:key]) {
        if (!self.window && [_attemptedKey isEqualToString:key]) _attemptedKey = nil;
        [self c18Revoke];
        return;
    }
    const CGPoint origin = self.bounds.origin;
    const CGRect body = CGRectMake(origin.x + C18BodyInset, origin.y + C18BodyInset,
                     s.width - 2 * C18BodyInset, s.height - 2 * C18BodyInset);
    const CGFloat innerRadius = MAX(s.radius - C18BodyInset, 0);
    const CALayerCornerCurve curve = s.continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!CGRectEqualToRect(_material.frame, body)) _material.frame = body;
    if (fabs(_material.layer.cornerRadius - innerRadius) > 1e-4) _material.layer.cornerRadius = innerRadius;
    if (_material.layer.cornerCurve != curve) _material.layer.cornerCurve = curve;
    [self c18LayoutTints:body radius:_material.layer.cornerRadius];
    /* No stretching: frames are the exact raster pixel dimensions / scale. */
    const CGRect edges = CGRectMake(origin.x - C18EdgeMargin, origin.y - C18EdgeMargin,
                                     s.edgeWidth / s.scale, s.edgeHeight / s.scale);
    const CGRect unit = CGRectMake(0, 0, 1, 1);
    if (!CGRectEqualToRect(_shadeLayer.frame, edges)) _shadeLayer.frame = edges;
    if (!CGRectEqualToRect(_glowLayer.frame, edges)) _glowLayer.frame = edges;
    if (!CGRectEqualToRect(_shadeLayer.contentsCenter, unit)) _shadeLayer.contentsCenter = unit;
    if (!CGRectEqualToRect(_glowLayer.contentsCenter, unit)) _glowLayer.contentsCenter = unit;
    if (!CGRectEqualToRect(_shadowLayer.contentsCenter, unit)) _shadowLayer.contentsCenter = unit;
    if (_shadeLayer.contentsScale != s.scale) _shadeLayer.contentsScale = s.scale;
    if (_glowLayer.contentsScale != s.scale) _glowLayer.contentsScale = s.scale;
    if (_shadeLayer.contents != (__bridge id)raster->shade) _shadeLayer.contents = (__bridge id)raster->shade;
    if (_glowLayer.contents != (__bridge id)raster->glow) _glowLayer.contents = (__bridge id)raster->glow;
    const CGRect shadowFrame = CGRectMake(origin.x - C18ShadowMargin, origin.y - C18ShadowMargin,
                                          s.shadowWidth / s.shadowScale, s.shadowHeight / s.shadowScale);
    if (!CGRectEqualToRect(_shadowLayer.frame, shadowFrame)) _shadowLayer.frame = shadowFrame;
    if (_shadowLayer.contentsScale != s.shadowScale) _shadowLayer.contentsScale = s.shadowScale;
    if (_shadowLayer.contents != (__bridge id)raster->shadow) _shadowLayer.contents = (__bridge id)raster->shadow;
    if (_material.hidden) _material.hidden = NO;
    if (!_resizeRim.hidden || !_resizeShadow.hidden) {
        _resizeRim.hidden=_resizeShadow.hidden=YES;
        _resizeRim.path=NULL;
        _resizeShadow.path=NULL;
        _resizeShadow.shadowPath=NULL;
    }
    if (_shadowLayer.hidden || _shadeLayer.hidden || _glowLayer.hidden)
        _shadowLayer.hidden = _shadeLayer.hidden = _glowLayer.hidden = NO;
    if (self.hidden) C18SetGaussianBackdropEnabled(_gaussianLayer, NO);
    [CATransaction commit];
    _installedRaster = raster;
    _installedCompact = NO;
    _installedKey = key;
    _installedSpec = s;
    _installedBounds = self.bounds;
    /* Full-layer atomic installation precedes the observable readiness event.
     * This means configured, not a promise about compositor presentation time. */
    [self c18SetReady:YES];
}

#include "C18GlassNativeClock.inc"

- (void)dealloc {
    if (_activeRequest)
        atomic_store_explicit(&_activeRequest->cancelled, true, memory_order_relaxed);
}

@end
