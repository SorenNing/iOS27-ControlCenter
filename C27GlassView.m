#import "C27GlassView.h"
#import "C27GlassMath.h"
#import "C27GaussianBackdrop.h"
#import "C27SliderAnimation.h"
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
static const CGFloat C27BodyInset = 2.0 / 3.0;
static const CGFloat C27EdgeMargin = 2.0;
static const CGFloat C27ShadowMargin = 17.0; /* ceil(3*2.8 + 8.03) */
static const size_t C27MaxDimension = 2048;
static const size_t C27MaxPixels = 1024 * 1024;
static const NSUInteger C27CacheLimit = 28 * 1024 * 1024;
static const NSUInteger C27CacheEntries = 64;

typedef struct {
    CGFloat width, height, radius, scale, shadowScale;
    size_t edgeWidth, edgeHeight, shadowWidth, shadowHeight;
    BOOL dark, continuous;
} C27GlassSpec;

@interface C27GlassRequest : NSObject {
@public
    atomic_bool cancelled;
}
@property(nonatomic) C27GlassSpec spec;
@property(nonatomic, copy) NSString *key;
@end
@implementation C27GlassRequest
- (instancetype)init {
    if ((self = [super init])) atomic_init(&cancelled, false);
    return self;
}
@end

@interface C27GlassRaster : NSObject {
@public
    CGImageRef shade, glow, shadow;
}
@property(nonatomic) NSUInteger cost;
@end
@implementation C27GlassRaster
- (void)dealloc {
    if (shade) CGImageRelease(shade);
    if (glow) CGImageRelease(glow);
    if (shadow) CGImageRelease(shadow);
}
@end

static BOOL C27Cancelled(C27GlassRequest *request) {
    return atomic_load_explicit(&request->cancelled, memory_order_relaxed);
}

static void C27FreeImageBytes(void *info, const void *bytes, size_t length) {
    (void)info; (void)length;
    free((void *)bytes);
}

/* Ownership of bytes is consumed, on success AND failure. Every rendered pixel
 * has R == G == B (black shade/shadow use RGB=0; white glow uses RGB=A), so on
 * little-endian ARM64 [R,G,B,A] is bit-identical to native GPU BGRA8888
 * (ByteOrder32Little | PremultipliedFirst), avoiding CPU swizzle on upload. */
static CGImageRef C27CreateRGBA(uint8_t *bytes, size_t width, size_t height) {
    if (!bytes) return NULL;
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, bytes,
                                      width * height * 4, C27FreeImageBytes);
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

static double C27GlowProfile(double depth, BOOL dark) {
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
typedef struct { uint8_t shade, glow; } C27EdgePixel;
static C27EdgePixel C27EvaluateEdge(C27GlassSDF g, BOOL dark) {
    C27EdgePixel pixel = {0, 0};
    const double d = g.distance, nx = g.normalX, ny = g.normalY;
    if (d > 4 || d < -150) return pixel;
    const double nx2 = nx * nx, ny2 = ny * ny;
    const double side = nx2 * nx2 * nx2;
    const double inside = C27GlassRimCoverage(d, nx, ny);
    const double near = C27GlassRimCoverage(d - 1.4, nx, ny);
    const double far = C27GlassRimCoverage(d - 2.8, nx, ny);
    double a = (near - inside) * (dark ? 0.70 * side : 0.12 + 0.23 * side)
             + (far - near) * (dark ? 0.34 * side : 0.06 + 0.11 * side);
    double level = 0;
    if (inside > 0) {
        const double depth = fmax(-d, 0);
        if (ny2 > 0.0 && depth < (dark ? 22.3 : 12.9)) {
            level = C27GlowProfile(depth / 1.35, dark) * (1.30 * 1.40 * 1.50) * (ny2 == 1.0 ? 1.0 : pow(ny2, 0.8)) * inside;
        }
        if (ny < 0) {
            const double t = (depth - 33) / 23.5;
            a += 0.016 * exp(-t * t) * ny2 * inside;
        }
        if (nx2 > 0.0) {
            const double t = depth / 45.5;
            a += 0.021 * exp(-t * t) * nx2 * inside;
        }
    }
    pixel.shade = (uint8_t)(C27GlassClamp(a * 1.50, 0, 1) * 255);
    pixel.glow = (uint8_t)C27GlassClamp(level, 0, 255);
    return pixel;
}

typedef struct {
    double qx;
    C27EdgePixel pixel;
    uint8_t ready;
} C27EdgeColumn;

static BOOL C27RenderEdges(C27GlassRequest *request, C27GlassRaster *raster) {
    const C27GlassSpec s = request.spec;
    const size_t count = s.edgeWidth * s.edgeHeight;
    uint8_t *shade = calloc(count, 4), *glow = calloc(count, 4);
    if (!shade || !glow) { free(shade); free(glow); return NO; }
    const double halfW = (s.width - 2 * C27BodyInset) * s.scale / 2;
    const double halfH = (s.height - 2 * C27BodyInset) * s.scale / 2;
    const double r = fmax(s.radius - C27BodyInset, 0) * s.scale;
    const double cx = (C27EdgeMargin + s.width / 2) * s.scale;
    const double cy = (C27EdgeMargin + s.height / 2) * s.scale;
    /* Per-render scratch only: <=64KiB, no global state or cache contention.
     * On allocation failure use the original uncached per-pixel evaluation. */
    C27EdgeColumn *columns = s.edgeWidth <= (64 * 1024) / sizeof(C27EdgeColumn)
                          ? calloc(s.edgeWidth, sizeof(C27EdgeColumn)) : NULL;
    const BOOL useCont = s.continuous && C27GlassShouldUseContinuous(halfW * 2.0, halfH * 2.0, r);
    const double clampedR = C27GlassClamp(r, 0.0, fmin(halfW, halfH));
    const double axisExtent = useCont ? clampedR * C27GlassContinuousExtentRatio : clampedR;
    /* Beyond this depth from all 4 box edges, C27EvaluateEdge is provably {0,0}
     * (glow stops at 22px, shade exp(-(170/45.5)^2) < 1e-6 -> uint8 0). */
    const double deepInteriorCut = 170.0 + (useCont ? 0.30 * clampedR : 0.0);
    const BOOL exactMirrorX = columns != NULL && (2.0 * cx == (double)s.edgeWidth);
    if (columns) {
        for (size_t x = 0; x < s.edgeWidth; ++x)
            columns[x].qx = fabs(x + 0.5 - cx) - (halfW - axisExtent);
    }
    size_t deepFlatRow = s.edgeHeight;
    for (size_t y = 0; y < s.edgeHeight; ++y) {
        if (C27Cancelled(request)) { free(columns); free(shade); free(glow); return NO; }
        const double dyAbs = fabs(y + 0.5 - cy);
        const double qy = dyAbs - (halfH - axisExtent);
        const BOOL yDeep = (halfH - dyAbs >= deepInteriorCut);
        if (columns && yDeep && qy <= 0.0 && deepFlatRow != s.edgeHeight) {
            const size_t rowBytes = s.edgeWidth * 4;
            __builtin_memcpy(shade + y * rowBytes, shade + deepFlatRow * rowBytes, rowBytes);
            __builtin_memcpy(glow + y * rowBytes, glow + deepFlatRow * rowBytes, rowBytes);
            continue;
        }
        C27EdgePixel rowPixel = {0, 0};
        BOOL rowReady = NO;
        for (size_t x = 0; x < s.edgeWidth; ++x) {
            if (yDeep && (halfW - fabs(x + 0.5 - cx) >= deepInteriorCut)) {
                continue;
            }
            const unsigned axis = columns ? C27GlassRoundedRectAxis(columns[x].qx, qy) : 0;
            C27EdgePixel pixel;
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
                const C27GlassSDF g = useCont
                    ? C27GlassContinuousRectSDF(x + 0.5 - cx, y + 0.5 - cy, halfW, halfH, r)
                    : C27GlassRoundedRectSDF(x + 0.5 - cx, y + 0.5 - cy, halfW, halfH, r);
                pixel = C27EvaluateEdge(g, s.dark);
                if (axis == 1) { columns[x].pixel = pixel; columns[x].ready = 1; }
                if (axis == 2) { rowPixel = pixel; rowReady = YES; }
            }
            if (pixel.shade || pixel.glow) {
                const size_t i = (y * s.edgeWidth + x) * 4;
                if (pixel.shade) shade[i + 3] = pixel.shade;
                if (pixel.glow) glow[i] = glow[i + 1] = glow[i + 2] = glow[i + 3] = pixel.glow;
            }
        }
        if (columns && yDeep && qy <= 0.0 && deepFlatRow == s.edgeHeight) {
            deepFlatRow = y;
        }
    }
    free(columns);
    raster->shade = C27CreateRGBA(shade, s.edgeWidth, s.edgeHeight);
    raster->glow = C27CreateRGBA(glow, s.edgeWidth, s.edgeHeight);
    return raster->shade && raster->glow;
}

/* Analytic horizontal Gaussian integral of each rounded-rectangle scanline,
 * followed by a bounded vertical Gaussian convolution. No height^2 matrices.
 * Shadow geometry is the OUTER contour, at 2x just like the reference.
 * sigma=2.8pt, downward offset=8.03pt, peak opacity=0.012. */
static BOOL C27RenderShadow(C27GlassRequest *request, C27GlassRaster *raster) {
    const C27GlassSpec s = request.spec;
    const double scale = s.shadowScale, sigma = 3.6 * scale, offset = 8.03 * scale;
    const double spread = sigma * sqrt(2.0), left = C27ShadowMargin * scale;
    const double top = C27ShadowMargin * scale + offset;
    const double r = s.radius * scale, shapeH = s.height * scale;
    const BOOL useCont = s.continuous && C27GlassShouldUseContinuous(s.width * scale, shapeH, r);
    const double cornerExtent = useCont ? r * C27GlassContinuousExtentRatio : r;
    const size_t rows = (size_t)ceil(shapeH);
    const size_t width = s.shadowWidth, height = s.shadowHeight;
    float *horizontal = calloc(rows * width, sizeof(float));
    uint8_t *bytes = calloc(width * height, 4);
    if (!horizontal || !bytes) { free(horizontal); free(bytes); return NO; }
    enum { C27ShadowStackMax = 2048 };
    double rowDy[C27ShadowStackMax];
    uint8_t rowValid[C27ShadowStackMax];
    const BOOL canTrackSym = rows <= C27ShadowStackMax;
    size_t firstFlat = rows, lastFlat = rows;
    for (size_t row = 0; row < rows; ++row) {
        if (C27Cancelled(request)) { free(horizontal); free(bytes); return NO; }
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
            const double inset = C27GlassContinuousCornerInset(cornerExtent - dy, r);
            start = left + inset;
            end = left + s.width * scale - inset;
        } else {
            const double half = sqrt(fmax(r * r - dy * dy, 0));
            start = left + r - half;
            end = left + s.width * scale - r + half;
        }
        float *dstRow = horizontal + row * width;
        const double invSpread = 1.0 / spread;
        const BOOL exactShadowMirrorX = (2.0 * left + s.width * scale == (double)width);
        const size_t xLimit = exactShadowMirrorX ? (width + 1) / 2 : width;
        for (size_t x = 0; x < xLimit; ++x) {
            const double px = x + 0.5;
            const double uStart = (px - start) * invSpread;
            const double uEnd = (px - end) * invSpread;
            /* |u| >= 6.0: erfc(6) < 2.2e-17, IEEE-754 float result is exact 0.0f / 1.0f. */
            if (uStart <= -6.0 || uEnd >= 6.0) continue;
            float val;
            if (uStart >= 6.0 && uEnd <= -6.0) {
                val = 1.0f;
            } else {
                val = (float)(0.5 * (erfc(uEnd) - erfc(uStart)));
            }
            dstRow[x] = val;
            if (exactShadowMirrorX) dstRow[width - 1 - x] = val;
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
    double acc[C27ShadowStackMax];
    const BOOL useRowAcc = width <= C27ShadowStackMax;
    size_t flatOutput = height;
    for (size_t y = 0; y < height; ++y) {
        if (C27Cancelled(request)) { free(horizontal); free(bytes); return NO; }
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
            const BOOL exactShadowMirrorX = (2.0 * left + s.width * scale == (double)width);
            const size_t xLim = exactShadowMirrorX ? (width + 1) / 2 : width;
            __builtin_memset(acc, 0, xLim * sizeof(double));
            for (int k = kMin; k <= kMax; ++k) {
                const float *src = horizontal + (size_t)(middle - k) * width;
                const double w = weights[k + reach];
                for (size_t x = 0; x < xLim; ++x) acc[x] += src[x] * w;
            }
            uint8_t *dst = bytes + y * width * 4;
            for (size_t x = 0; x < xLim; ++x) {
                const uint8_t a = (uint8_t)(C27GlassClamp(acc[x] * (0.012 * 1.50), 0, 1) * 255 + 0.5);
                if (a) {
                    dst[x * 4 + 3] = a;
                    if (exactShadowMirrorX) dst[(width - 1 - x) * 4 + 3] = a;
                }
            }
        } else {
            for (size_t x = 0; x < width; ++x) {
                double coverage = 0;
                for (int k = kMin; k <= kMax; ++k) {
                    const int row = middle - k;
                    coverage += horizontal[(size_t)row * width + x] * weights[k + reach];
                }
                bytes[(y * width + x) * 4 + 3] = (uint8_t)
                           (C27GlassClamp(coverage * (0.012 * 1.50), 0, 1) * 255 + 0.5);
            }
        }
    }
    free(horizontal);
    raster->shadow = C27CreateRGBA(bytes, width, height);
    return raster->shadow != NULL;
}

static dispatch_queue_t C27RasterQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("cc27.glass.rasters", DISPATCH_QUEUE_SERIAL);
        dispatch_set_target_queue(queue,
                    dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    });
    return queue;
}

/* Only the serial raster queue and synchronous lookup access this strict,
 * cost-accounted LRU. Live views also own their installed images; 48MiB caps
 * the GLOBAL CACHE, not the total number of caller-created visible views. */
static os_unfair_lock C27CacheLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, C27GlassRaster *> *C27CacheMap;
static NSMutableArray<NSString *> *C27CacheOrder;
static NSUInteger C27CacheCost;

static C27GlassRaster *C27LookupCachedRaster(NSString *key) {
    if (!key) return nil;
    os_unfair_lock_lock(&C27CacheLock);
    C27GlassRaster *raster = C27CacheMap[key];
    if (raster) {
        [C27CacheOrder removeObject:key];
        [C27CacheOrder addObject:key];
    }
    os_unfair_lock_unlock(&C27CacheLock);
    return raster;
}

static C27GlassRaster *C27CachedRaster(C27GlassRequest *request) {
    if (C27Cancelled(request)) return nil;
    C27GlassRaster *raster = C27LookupCachedRaster(request.key);
    if (raster) return raster;
    raster = [C27GlassRaster new];
    if (!C27RenderEdges(request, raster) || !C27RenderShadow(request, raster) ||
        C27Cancelled(request)) return nil;
    const C27GlassSpec s = request.spec;
    raster.cost = (s.edgeWidth * s.edgeHeight * 2 +
                   s.shadowWidth * s.shadowHeight) * 4;
    os_unfair_lock_lock(&C27CacheLock);
    if (!C27CacheMap) {
        C27CacheMap = [NSMutableDictionary dictionary];
        C27CacheOrder = [NSMutableArray array];
    }
    C27GlassRaster *existing = C27CacheMap[request.key];
    if (existing) {
        [C27CacheOrder removeObject:request.key];
        [C27CacheOrder addObject:request.key];
        os_unfair_lock_unlock(&C27CacheLock);
        return existing;
    }
    while (C27CacheOrder.count && (C27CacheOrder.count >= C27CacheEntries ||
                                   C27CacheCost + raster.cost > C27CacheLimit)) {
        NSString *oldest = C27CacheOrder.firstObject;
        C27CacheCost -= C27CacheMap[oldest].cost;
        [C27CacheMap removeObjectForKey:oldest];
        [C27CacheOrder removeObjectAtIndex:0];
    }
    if (raster.cost <= C27CacheLimit) {
        C27CacheMap[request.key] = raster;
        [C27CacheOrder addObject:request.key];
        C27CacheCost += raster.cost;
    }
    os_unfair_lock_unlock(&C27CacheLock);
    return raster;
}

/* Validation precedes every conversion to size_t and every allocation. */
static BOOL C27MakeSpec(CGSize size, CGFloat radius, CGFloat scale, BOOL dark,
                        C27GlassSpec *outSpec) {
    if (!isfinite(size.width) || !isfinite(size.height) ||
        !isfinite(scale) || scale < 1 || scale > 4 ||
        size.width <= 2 * C27BodyInset || size.height <= 2 * C27BodyInset ||
        size.width > 2048 || size.height > 2048) return NO;
    const double w=size.width, h=size.height;
    scale=C27GlassRasterScale(w,h,C27EdgeMargin,scale,C27MaxDimension,C27MaxPixels);
    const double shadowScale=C27GlassRasterScale(w,h,C27ShadowMargin,2,C27MaxDimension,C27MaxPixels);
    if (!(scale>0) || !(shadowScale>0)) return NO;
    if (w <= 2 * C27BodyInset || h <= 2 * C27BodyInset) return NO;
    const double maxR = fmin(w, h) / 2;
    const double r = fmin(fmax(radius, 0), maxR);
    const double ew = ceil((w + C27EdgeMargin * 2) * scale);
    const double eh = ceil((h + C27EdgeMargin * 2) * scale);
    const double sw = ceil((w + C27ShadowMargin * 2) * shadowScale);
    const double sh = ceil((h + C27ShadowMargin * 2) * shadowScale);
    if (ew > C27MaxDimension || eh > C27MaxDimension ||
        sw > C27MaxDimension || sh > C27MaxDimension ||
        ew * eh > C27MaxPixels || sw * sh > C27MaxPixels) return NO;
    *outSpec = (C27GlassSpec){ w, h, r, scale, shadowScale,
                              (size_t)ew, (size_t)eh, (size_t)sw, (size_t)sh, dark,
                              NO };
    return YES;
}

static NSString *C27SpecKey(C27GlassSpec s) {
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

@interface C27GlassView () {
    UIVisualEffectView *_material;
    CALayer *_gaussianLayer;
    CALayer *_neutralTintLayer, *_warmTintLayer;
    CALayer *_transitionShadowLayer, *_transitionShadeLayer, *_transitionShadeInnerLayer;
    CALayer *_transitionRimGroup, *_transitionTailGlowLayer, *_transitionOuterBloomLayer, *_transitionInnerGlowLayer, *_transitionMidGlowLayer, *_transitionRimLayer;
    CALayer *_shadowLayer, *_shadeLayer, *_glowLayer;
    CAGradientLayer *_transitionRimMask, *_transitionShadeMask;
    NSArray<NSNumber *> *_committedRimMaskLocations, *_committedShadeMaskLocations;
    CGFloat _committedTransitionScale;
    CAShapeLayer *_resizeRim, *_resizeShadow;
    C27GlassRequest *_activeRequest;
    C27GlassRaster *_installedRaster;
    C27GlassSpec _desiredSpec, _installedSpec;
    CGRect _installedBounds;
    NSString *_desiredKey, *_installedKey, *_attemptedKey, *_glassBackdropGroupName;
    NSMutableSet<NSString *> *_nativeClockKeys;
    NSHashTable<CALayer *> *_nativeClockSublayers;
    CFAbsoluteTime _lastChange;
    NSUInteger _transitionRimEpoch;
    int8_t _lastBackdropState;
    BOOL _flushScheduled, _glassContinuousCorners, _followingTransition, _installedCompact, _transitionRimActive, _glassBackdropSuspended, _radiusChangedInTransition;
}
@property(nonatomic, readwrite) BOOL ready;
- (void)c27Setup;
- (void)c27ApplyBackdropGroupName;
- (void)c27SetTransitionRimActive:(BOOL)active animated:(BOOL)animated;
- (void)c27Revoke;
- (void)c27SetReady:(BOOL)ready;
- (void)c27RefreshGeometry;
- (void)c27ScheduleImmediate:(BOOL)immediate;
- (void)c27FlushNow:(BOOL)immediate;
- (void)c27Preview:(C27GlassSpec)spec;
- (void)c27RetargetRaster:(C27GlassSpec)spec;
- (BOOL)c27InstallCompact:(C27GlassSpec)spec key:(NSString *)key;
- (void)c27LayoutTints:(CGRect)body radius:(CGFloat)radius;
- (void)c27Schedule;
- (void)c27Flush;
- (void)c27Install:(C27GlassRaster *)raster spec:(C27GlassSpec)spec key:(NSString *)key;
@end

@implementation C27GlassView

+ (void)trimMemoryCaches {
    os_unfair_lock_lock(&C27CacheLock);
    [C27CacheMap removeAllObjects];
    [C27CacheOrder removeAllObjects];
    C27CacheCost = 0;
    os_unfair_lock_unlock(&C27CacheLock);
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) [self c27Setup];
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super initWithCoder:coder])) [self c27Setup];
    return self;
}

- (void)c27Setup {
    _glassCornerRadius = CGFLOAT_MAX;
    _lastBackdropState = -1;
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.userInteractionEnabled = NO;
    /* Outward rims/shadow stay unclipped. Never change the host's geometry. */
    self.clipsToBounds = NO;
    /* Prevent 25+ offscreen FBO allocations during CC fade-in/out and expand fades. */
    self.layer.allowsGroupOpacity = NO;
    _shadowLayer = [CALayer layer];
    _shadeLayer = [CALayer layer];
    _glowLayer = [CALayer layer];
    NSDictionary *actions = @{ @"bounds": NSNull.null, @"position": NSNull.null,
        @"contents": NSNull.null, @"hidden": NSNull.null,
        @"cornerRadius": NSNull.null, @"contentsScale": NSNull.null,
        @"locations": NSNull.null };
    for (CALayer *layer in @[_shadowLayer, _shadeLayer, _glowLayer]) {
        layer.actions = actions;
        layer.allowsGroupOpacity = NO;
        layer.hidden = YES;
    }
    [self.layer addSublayer:_shadowLayer];
    _transitionShadowLayer=[CALayer layer];
    _transitionShadowLayer.actions=actions;
    _transitionShadowLayer.allowsGroupOpacity=NO;
    _transitionShadowLayer.backgroundColor=UIColor.blackColor.CGColor;
    _transitionShadowLayer.shadowColor=UIColor.blackColor.CGColor;
    _transitionShadowLayer.shadowOpacity=1.0;
    _transitionShadowLayer.shadowRadius=3.6;
    _transitionShadowLayer.shadowOffset=CGSizeMake(0,8.03);
    _transitionShadowLayer.opacity=0;
    _transitionShadowLayer.hidden=YES;
    [self.layer addSublayer:_transitionShadowLayer];
    UIBlurEffect *effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleLight];
    _material = [[UIVisualEffectView alloc] initWithEffect:effect];
    _material.userInteractionEnabled = NO;
    _material.clipsToBounds = YES;
    _material.layer.cornerCurve = kCACornerCurveCircular;
    _material.hidden = YES;
    [self addSubview:_material];
    // Additional transparent backdrop only: no extra white tint and no capture
    // of the module's labels, glyphs or value fill above this glass plate.
    _gaussianLayer=C27CreateGaussianBackdrop();
    if (_gaussianLayer) [self.layer insertSublayer:_gaussianLayer above:_material.layer];
    _neutralTintLayer=[CALayer layer];
    _neutralTintLayer.allowsGroupOpacity=NO;
    _neutralTintLayer.backgroundColor=[UIColor colorWithWhite:0.40 alpha:0.30].CGColor;
    _neutralTintLayer.hidden=YES;
    [self.layer addSublayer:_neutralTintLayer];
    _warmTintLayer=[CALayer layer];
    _warmTintLayer.allowsGroupOpacity=NO;
    _warmTintLayer.backgroundColor=[UIColor colorWithRed:0.46 green:0.44 blue:0.41 alpha:0.10].CGColor;
    _warmTintLayer.hidden=YES;
    [self.layer addSublayer:_warmTintLayer];
    // Outer black side-shade matching C27EvaluateEdge: d in [0..2.8px / scale] outside body.
    // Two concentric bands (outer [0..2.8px], inner [0..1.4px]) under an nx^6 horizontal mask.
    _transitionShadeLayer=[CALayer layer];
    _transitionShadeLayer.actions=actions;
    _transitionShadeLayer.allowsGroupOpacity=NO;
    _transitionShadeLayer.backgroundColor=NULL;
    _transitionShadeLayer.borderWidth=2.8 / 3.0;
    _transitionShadeLayer.borderColor=[UIColor colorWithWhite:0.0 alpha:0.255].CGColor;
    _transitionShadeLayer.opacity=0;
    _transitionShadeLayer.hidden=YES;
    _transitionShadeInnerLayer=[CALayer layer];
    _transitionShadeInnerLayer.actions=actions;
    _transitionShadeInnerLayer.allowsGroupOpacity=NO;
    _transitionShadeInnerLayer.backgroundColor=NULL;
    _transitionShadeInnerLayer.borderWidth=1.4 / 3.0;
    _transitionShadeInnerLayer.borderColor=[UIColor colorWithWhite:0.0 alpha:0.3624].CGColor;
    [_transitionShadeLayer addSublayer:_transitionShadeInnerLayer];
    _transitionShadeMask=[CAGradientLayer layer];
    _transitionShadeMask.actions=actions;
    _transitionShadeMask.startPoint=CGPointMake(0.0,0.5);
    _transitionShadeMask.endPoint=CGPointMake(1.0,0.5);
    _transitionShadeMask.locations=@[@0.0,@0.01,@0.025,@0.045,@0.07,@0.93,@0.955,@0.975,@0.99,@1.0];
    _transitionShadeMask.colors=@[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:1.00].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.69].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.35].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.12].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.00].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.00].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.12].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.35].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.69].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:1.00].CGColor
    ];
    _transitionShadeLayer.mask=_transitionShadeMask;
    [self.layer addSublayer:_transitionShadeLayer];
    // 5-band scale-adaptive additive inner glow matching C27GlowProfile (0..21px / scale,
    // sourceOver-solved RMSE < 2.9/255 dark & < 1.6/255 light) under a flat-top ny^1.6 vertical mask
    // (1.0 across the top/bottom flat rim band, strictly 0.0 on straight vertical walls y in [r, H-r]).
    _transitionRimGroup=[CALayer layer];
    _transitionRimGroup.actions=actions;
    _transitionRimGroup.backgroundColor=NULL;
    _transitionRimGroup.compositingFilter=@"plusL";
    _transitionRimGroup.opacity=0;
    _transitionRimGroup.hidden=YES;
    _transitionTailGlowLayer=[CALayer layer];
    _transitionTailGlowLayer.actions=actions;
    _transitionTailGlowLayer.allowsGroupOpacity=NO;
    _transitionTailGlowLayer.backgroundColor=NULL;
    _transitionTailGlowLayer.borderWidth=12.53 / 3.0;
    _transitionTailGlowLayer.borderColor=[UIColor colorWithWhite:1.0 alpha:0.0200].CGColor;
    [_transitionRimGroup addSublayer:_transitionTailGlowLayer];
    _transitionOuterBloomLayer=[CALayer layer];
    _transitionOuterBloomLayer.actions=actions;
    _transitionOuterBloomLayer.allowsGroupOpacity=NO;
    _transitionOuterBloomLayer.backgroundColor=NULL;
    _transitionOuterBloomLayer.borderWidth=7.06 / 3.0;
    _transitionOuterBloomLayer.borderColor=[UIColor colorWithWhite:1.0 alpha:0.0337].CGColor;
    [_transitionRimGroup addSublayer:_transitionOuterBloomLayer];
    _transitionInnerGlowLayer=[CALayer layer];
    _transitionInnerGlowLayer.actions=actions;
    _transitionInnerGlowLayer.allowsGroupOpacity=NO;
    _transitionInnerGlowLayer.backgroundColor=NULL;
    _transitionInnerGlowLayer.borderWidth=4.16 / 3.0;
    _transitionInnerGlowLayer.borderColor=[UIColor colorWithWhite:1.0 alpha:0.1246].CGColor;
    [_transitionRimGroup addSublayer:_transitionInnerGlowLayer];
    _transitionMidGlowLayer=[CALayer layer];
    _transitionMidGlowLayer.actions=actions;
    _transitionMidGlowLayer.allowsGroupOpacity=NO;
    _transitionMidGlowLayer.backgroundColor=NULL;
    _transitionMidGlowLayer.borderWidth=2.86 / 3.0;
    _transitionMidGlowLayer.borderColor=[UIColor colorWithWhite:1.0 alpha:0.1568].CGColor;
    [_transitionRimGroup addSublayer:_transitionMidGlowLayer];
    _transitionRimLayer=[CALayer layer];
    _transitionRimLayer.actions=actions;
    _transitionRimLayer.allowsGroupOpacity=NO;
    _transitionRimLayer.backgroundColor=NULL;
    _transitionRimLayer.borderWidth=1.55 / 3.0;
    _transitionRimLayer.borderColor=[UIColor colorWithWhite:1.0 alpha:0.2089].CGColor;
    [_transitionRimGroup addSublayer:_transitionRimLayer];
    _transitionRimMask=[CAGradientLayer layer];
    _transitionRimMask.actions=actions;
    _transitionRimMask.startPoint=CGPointMake(0.5,0.0);
    _transitionRimMask.endPoint=CGPointMake(0.5,1.0);
    _transitionRimMask.locations=@[@0.0,@0.015,@0.055,@0.11,@0.15,@0.85,@0.89,@0.945,@0.985,@1.0];
    _transitionRimMask.colors=@[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:1.000].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:1.000].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.620].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.250].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.000].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.000].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.250].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.620].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:1.000].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:1.000].CGColor
    ];
    _transitionRimGroup.mask=_transitionRimMask;
    [self.layer addSublayer:_transitionRimGroup];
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
    [self c27RefreshGeometry];
    [self setNeedsLayout];
}

- (BOOL)glassContinuousCorners { return _glassContinuousCorners; }
- (void)setGlassContinuousCorners:(BOOL)continuous {
    if (_glassContinuousCorners==continuous) return;
    _glassContinuousCorners=continuous;
    [self c27RefreshGeometry];
    [self setNeedsLayout];
}

- (NSString *)glassBackdropGroupName { return _glassBackdropGroupName; }
- (void)setGlassBackdropGroupName:(NSString *)groupName {
    if (_glassBackdropGroupName == groupName ||
        [_glassBackdropGroupName isEqualToString:groupName]) return;
    _glassBackdropGroupName = [groupName copy];
    [self c27ApplyBackdropGroupName];
}

- (void)c27ApplyBackdropGroupName {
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
    NSString *gaussGroup = _glassBackdropGroupName.length
        ? [_glassBackdropGroupName stringByAppendingString:@".gb"] : nil;
    C27SetGaussianBackdropGroupName(_gaussianLayer, gaussGroup);
}

- (BOOL)glassBackdropSuspended { return _glassBackdropSuspended; }
- (void)setGlassBackdropSuspended:(BOOL)suspended {
    if (_glassBackdropSuspended == suspended) return;
    _glassBackdropSuspended = suspended;
    [self c27SyncBackdropActive];
}

- (void)c27SetTransitionRimActive:(BOOL)active animated:(BOOL)animated {
    // Never reveal a stale-radius 9-slice raster before the target-radius
    // raster has been installed; keep the lockstep transition rim active until
    // c27Install: delivers the matching curvature.
    if (!active && _installedRaster && _desiredSpec.width > 0 &&
        fabs(_installedSpec.radius - _desiredSpec.radius) > 1.0) {
        if (!_followingTransition && !_nativeClockKeys.count) {
            _attemptedKey = nil;
            [self c27ScheduleImmediate:YES];
        }
        return;
    }
    const BOOL dark = _desiredSpec.dark;
    const CGFloat invScale = 1.0 / (_desiredSpec.scale > 0.5 ? _desiredSpec.scale : 3.0);
    const CGFloat rimAlpha = dark ? 0.2839 : 0.2089;
    const CGFloat midAlpha = dark ? 0.1899 : 0.1568;
    const CGFloat innerAlpha = dark ? 0.1559 : 0.1246;
    const CGFloat bloomAlpha = dark ? 0.0527 : 0.0337;
    const CGFloat tailAlpha = dark ? 0.0320 : 0.0200;
    const CGFloat rimW = (dark ? 1.58 : 1.55) * invScale;
    const CGFloat midW = (dark ? 3.08 : 2.86) * invScale;
    const CGFloat innerW = (dark ? 4.34 : 4.16) * invScale;
    const CGFloat bloomW = (dark ? 10.05 : 7.06) * invScale;
    const CGFloat tailW = (dark ? 20.35 : 12.53) * invScale;
    const CGFloat shadeOuterAlpha = dark ? 0.510 : 0.255;
    const CGFloat shadeInnerAlpha = dark ? 1.000 : 0.3624;
    void (^applyStyle)(void) = ^{
        _transitionRimLayer.borderWidth = rimW;
        _transitionRimLayer.borderColor = [UIColor colorWithWhite:1.0 alpha:rimAlpha].CGColor;
        _transitionMidGlowLayer.borderWidth = midW;
        _transitionMidGlowLayer.borderColor = [UIColor colorWithWhite:1.0 alpha:midAlpha].CGColor;
        _transitionInnerGlowLayer.borderWidth = innerW;
        _transitionInnerGlowLayer.borderColor = [UIColor colorWithWhite:1.0 alpha:innerAlpha].CGColor;
        _transitionOuterBloomLayer.borderWidth = bloomW;
        _transitionOuterBloomLayer.borderColor = [UIColor colorWithWhite:1.0 alpha:bloomAlpha].CGColor;
        _transitionTailGlowLayer.borderWidth = tailW;
        _transitionTailGlowLayer.borderColor = [UIColor colorWithWhite:1.0 alpha:tailAlpha].CGColor;
        _transitionShadeLayer.borderWidth = 2.8 * invScale;
        _transitionShadeLayer.borderColor = [UIColor colorWithWhite:0.0 alpha:shadeOuterAlpha].CGColor;
        _transitionShadeInnerLayer.borderWidth = 1.4 * invScale;
        _transitionShadeInnerLayer.borderColor = [UIColor colorWithWhite:0.0 alpha:shadeInnerAlpha].CGColor;
    };
    if (_transitionRimActive == active) {
        if (active) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            applyStyle();
            [CATransaction commit];
        }
        return;
    }
    _transitionRimActive = active;
    const NSUInteger epoch = ++_transitionRimEpoch;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [_shadeLayer removeAnimationForKey:@"c27.rim.fade"];
    [_glowLayer removeAnimationForKey:@"c27.rim.fade"];
    [_shadowLayer removeAnimationForKey:@"c27.rim.fade"];
    [_transitionRimGroup removeAnimationForKey:@"c27.rim.fade"];
    [_transitionShadeLayer removeAnimationForKey:@"c27.rim.fade"];
    [_transitionShadowLayer removeAnimationForKey:@"c27.rim.fade"];
    if (active) {
        applyStyle();
        _transitionRimGroup.hidden = NO;
        _transitionRimGroup.opacity = 1;
        _transitionShadeLayer.hidden = NO;
        _transitionShadeLayer.opacity = 1;
        _transitionShadowLayer.hidden = NO;
        _transitionShadowLayer.opacity = 0.018f;
        _shadeLayer.opacity = 0;
        _glowLayer.opacity = 0;
        _shadowLayer.opacity = 0;
        _material.layer.borderWidth = 0;
        _material.layer.borderColor = NULL;
        if (animated && self.window && !self.hidden) {
            CABasicAnimation *fadeOut = [CABasicAnimation animationWithKeyPath:@"opacity"];
            fadeOut.fromValue = @1.0;
            fadeOut.toValue = @0.0;
            fadeOut.duration = 0.06;
            fadeOut.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            [_shadeLayer addAnimation:fadeOut forKey:@"c27.rim.fade"];
            [_glowLayer addAnimation:fadeOut forKey:@"c27.rim.fade"];
            [_shadowLayer addAnimation:fadeOut forKey:@"c27.rim.fade"];
            CABasicAnimation *fadeIn = [CABasicAnimation animationWithKeyPath:@"opacity"];
            fadeIn.fromValue = @0.0;
            fadeIn.toValue = @1.0;
            fadeIn.duration = 0.06;
            fadeIn.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            [_transitionRimGroup addAnimation:fadeIn forKey:@"c27.rim.fade"];
            [_transitionShadeLayer addAnimation:[fadeIn copy] forKey:@"c27.rim.fade"];
            CABasicAnimation *shFadeIn = [CABasicAnimation animationWithKeyPath:@"opacity"];
            shFadeIn.fromValue = @0.0;
            shFadeIn.toValue = @0.018;
            shFadeIn.duration = 0.06;
            shFadeIn.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            [_transitionShadowLayer addAnimation:shFadeIn forKey:@"c27.rim.fade"];
        }
    } else {
        _shadeLayer.opacity = 1;
        _glowLayer.opacity = 1;
        _shadowLayer.opacity = 1;
        _material.layer.borderWidth = 0;
        _material.layer.borderColor = NULL;
        _transitionRimGroup.opacity = 0;
        _transitionShadeLayer.opacity = 0;
        _transitionShadowLayer.opacity = 0;
        if (animated && self.window && !self.hidden) {
            CABasicAnimation *fadeIn = [CABasicAnimation animationWithKeyPath:@"opacity"];
            fadeIn.fromValue = @0.0;
            fadeIn.toValue = @1.0;
            fadeIn.duration = 0.08;
            fadeIn.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
            [_shadeLayer addAnimation:fadeIn forKey:@"c27.rim.fade"];
            [_glowLayer addAnimation:fadeIn forKey:@"c27.rim.fade"];
            [_shadowLayer addAnimation:fadeIn forKey:@"c27.rim.fade"];
            CABasicAnimation *fadeOut = [CABasicAnimation animationWithKeyPath:@"opacity"];
            fadeOut.fromValue = @1.0;
            fadeOut.toValue = @0.0;
            fadeOut.duration = 0.08;
            fadeOut.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
            [_transitionRimGroup addAnimation:fadeOut forKey:@"c27.rim.fade"];
            [_transitionShadeLayer addAnimation:[fadeOut copy] forKey:@"c27.rim.fade"];
            CABasicAnimation *shFadeOut = [CABasicAnimation animationWithKeyPath:@"opacity"];
            shFadeOut.fromValue = @0.018;
            shFadeOut.toValue = @0.0;
            shFadeOut.duration = 0.08;
            shFadeOut.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
            [_transitionShadowLayer addAnimation:shFadeOut forKey:@"c27.rim.fade"];
            __weak C27GlassView *weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 90 * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                C27GlassView *view = weakSelf;
                if (!view || view->_transitionRimEpoch != epoch || view->_transitionRimActive) return;
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                view->_transitionRimGroup.hidden = YES;
                view->_transitionShadeLayer.hidden = YES;
                view->_transitionShadowLayer.hidden = YES;
                [CATransaction commit];
            });
        } else {
            _transitionRimGroup.hidden = YES;
            _transitionShadeLayer.hidden = YES;
            _transitionShadowLayer.hidden = YES;
        }
    }
    [CATransaction commit];
}

- (void)settleTransitionRimEarly {
    if (!_transitionRimActive) return;
    if (_installedRaster && !_installedCompact && _desiredSpec.width > 0 &&
        fabs(_installedSpec.width - _desiredSpec.width) <= 1.0 &&
        fabs(_installedSpec.height - _desiredSpec.height) <= 1.0 &&
        fabs(_installedSpec.radius - _desiredSpec.radius) <= 1.0) {
        if (_nativeClockKeys.count) {
            [self c27RetargetRaster:_desiredSpec];
        }
        _radiusChangedInTransition = NO;
        [self c27SetTransitionRimActive:NO animated:YES];
    } else if (_desiredKey && ![_attemptedKey isEqualToString:_desiredKey]) {
        [self c27ScheduleImmediate:YES];
    }
}

- (void)c27SyncBackdropActive {
    BOOL visible = !_glassBackdropSuspended && self.window != nil && !self.hidden &&
                   self.alpha > 0.01 && self.layer.opacity > 0.01f;
    BOOL gaussOn = visible && !_gaussianLayer.hidden;
    BOOL matOn = visible && !_material.hidden;
    int8_t state = (int8_t)((gaussOn ? 2 : 0) | (matOn ? 1 : 0));
    if (state == _lastBackdropState) return;
    _lastBackdropState = state;
    C27SetGaussianBackdropEnabled(_gaussianLayer, gaussOn);
    C27SetBackdropLayersEnabled(_material.layer, matOn, 3);
}

- (void)setHidden:(BOOL)hidden {
    const BOOL old = self.hidden;
    [super setHidden:hidden];
    if (old != hidden) {
        [self c27SyncBackdropActive];
    }
}

- (void)setAlpha:(CGFloat)alpha {
    const BOOL wasVisible = !self.hidden && self.alpha > 0.01;
    [super setAlpha:alpha];
    const BOOL nowVisible = !self.hidden && self.alpha > 0.01;
    if (wasVisible != nowVisible) {
        [self c27SyncBackdropActive];
    }
}

- (void)followTransitionBounds:(CGRect)bounds radius:(CGFloat)radius {
    C27GlassSpec spec;
    CGFloat scale=MAX(self.window.screen.scale,1);
    BOOL dark=self.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark;
    if (!self.window || !C27MakeSpec(bounds.size,radius,scale,dark,&spec)) return;
    spec.continuous=_glassContinuousCorners && C27GlassShouldUseContinuous(spec.width,spec.height,spec.radius);
    if (!_followingTransition) {
        if (!_committedRimMaskLocations.count && _transitionRimMask.locations.count == 10) {
            _committedRimMaskLocations = _transitionRimMask.locations;
        }
        if (!_committedShadeMaskLocations.count && _transitionShadeMask.locations.count == 10) {
            _committedShadeMaskLocations = _transitionShadeMask.locations;
        }
        if (_committedTransitionScale <= 0.5 && _installedSpec.scale > 0.5) {
            _committedTransitionScale = _installedSpec.scale;
        }
        _followingTransition=YES;
        if (_activeRequest) {
            atomic_store_explicit(&_activeRequest->cancelled, true, memory_order_relaxed);
            _activeRequest=nil;
        }
        _desiredKey=nil; _attemptedKey=nil;
    }
    _glassCornerRadius=spec.radius;
    if (!CGRectEqualToRect(self.bounds,bounds)) [super setBounds:bounds];
    NSString *key=C27SpecKey(spec);
    BOOL radiusShift = _installedRaster && fabs(_installedSpec.radius - spec.radius) > 1.5;
    if (radiusShift) _radiusChangedInTransition = YES;
    _desiredSpec=spec;
    _desiredKey=key;
    // Repeated display samples at the same radius/size must not replace an
    // image or re-run the renderer. The body still follows bounds.origin.
    if (_installedRaster && [_installedKey isEqualToString:key]) {
        if (_installedCompact) [self c27RetargetRaster:spec];
        else [self c27Install:_installedRaster spec:spec key:key];
        return;
    }
    C27GlassRaster *cached=C27LookupCachedRaster(key);
    if (cached) {
        if (radiusShift) [self c27SetTransitionRimActive:YES animated:NO];
        [self c27Install:cached spec:spec key:key];
        return;
    }
    // When radius/scale/theme match the active raster (e.g. bounds-only resize
    // or spring tail), pure GPU 9-slice retarget avoids all CPU raster work.
    if (_installedRaster && _installedSpec.dark==spec.dark && _installedSpec.continuous==spec.continuous &&
        _installedSpec.scale==spec.scale &&
        _installedSpec.shadowScale==spec.shadowScale && fabs(_installedSpec.radius-spec.radius)<0.5) {
        [self c27RetargetRaster:spec];
        [self c27SetReady:YES];
        return;
    }
    // The old implementation stretched the last bitmap with its old radius,
    // then snapped back to a different contour when the final raster arrived.
    // Build a bounded sprite with the CURRENT radius, preserving optical scale.
    // Whenever radius shifts across states (e.g. capsule sliders 34pt<->62pt or
    // Now Playing 40pt<->22pt), mute mismatched 9-slice rasters and show the
    // lockstep plusL transition rim so edges stay continuous without ghosting.
    BOOL radiusMismatch = _installedRaster && fabs(_installedSpec.radius - spec.radius) > 1.5;
    if (_installedRaster && (radiusMismatch || _transitionRimActive || _radiusChangedInTransition)) {
        // While the live GPU transition rim owns the border during a radius
        // jump, skip rendering a throwaway compact sprite and pre-render the
        // true full-resolution destination SDF in the background so it is
        // ready the instant visual motion settles (~220ms).
        [self c27SetTransitionRimActive:YES animated:NO];
        [self c27RetargetRaster:spec];
        [self c27SetReady:YES];
        [self c27ScheduleImmediate:YES];
        return;
    }
    if ([self c27InstallCompact:spec key:key]) {
        if (radiusMismatch && fabs(_installedSpec.radius - spec.radius) > 1.5) {
            [self c27SetTransitionRimActive:YES animated:NO];
        }
        return;
    }
    // Allocation failure: keep the last composite, never hide its real effects.
    if (_installedRaster) [self c27RetargetRaster:spec];
    else [self c27Preview:spec];
    [self c27SetReady:YES];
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
    [self c27RefreshGeometry];
    if (_installedCompact || ![_installedKey isEqualToString:_desiredKey]) [self c27ScheduleImmediate:YES];
    if (!_nativeClockKeys.count) {
        _radiusChangedInTransition = NO;
        [self c27SetTransitionRimActive:NO animated:YES];
    }
    [self setNeedsLayout];
}

- (void)setBounds:(CGRect)bounds {
    const CGRect old = self.bounds;
    [super setBounds:bounds];
    if (_material && !CGRectEqualToRect(old, self.bounds)) [self c27RefreshGeometry];
}

- (void)setFrame:(CGRect)frame {
    const CGRect old = self.bounds;
    [super setFrame:frame];
    if (_material && !CGRectEqualToRect(old, self.bounds)) [self c27RefreshGeometry];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self c27RefreshGeometry];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    _lastBackdropState = -1;
    if (!self.window) {
        C27SetGaussianBackdropEnabled(_gaussianLayer, NO);
        C27SetBackdropLayersEnabled(_material.layer, NO, 3);
        _lastBackdropState = 0;
        // UIKit may temporarily detach a module during expand/collapse or edit
        // transitions. Keep the last complete Light/rim/shadow composite.
        if (_activeRequest)
            atomic_store_explicit(&_activeRequest->cancelled, true, memory_order_relaxed);
        return;
    }
    [self c27SyncBackdropActive];
    if (![_installedKey isEqualToString:_desiredKey]) _attemptedKey = nil;
    [self c27RefreshGeometry];
    [self setNeedsLayout];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self c27RefreshGeometry];
}

- (void)c27SetReady:(BOOL)ready {
    if (_ready == ready) return;
    self.ready = ready;
    if (self.readinessChanged) self.readinessChanged(self);
}

- (void)c27Revoke {
    /* Publish not-ready before releasing any component. Does not touch any
     * superview/background. The owner checks ready to retain its fallback. */
    [self c27SetReady:NO];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _material.hidden = YES;
    _gaussianLayer.hidden = YES;
    C27SetGaussianBackdropEnabled(_gaussianLayer, NO);
    C27SetBackdropLayersEnabled(_material.layer, NO, 3);
    _neutralTintLayer.hidden=YES;
    _warmTintLayer.hidden=YES;
    _transitionRimGroup.hidden=YES;
    _transitionRimGroup.opacity=0;
    _transitionShadeLayer.hidden=YES;
    _transitionShadeLayer.opacity=0;
    _transitionShadowLayer.hidden=YES;
    _transitionShadowLayer.opacity=0;
    _transitionRimActive=NO;
    _material.layer.borderWidth=0;
    _material.layer.borderColor=NULL;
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
    _installedSpec = (C27GlassSpec){0};
    _installedBounds = CGRectNull;
}

- (void)c27RefreshGeometry {
    if (!_material || _followingTransition) return;
    CGFloat scale = self.window.screen.scale;
    if (scale <= 0) scale = self.traitCollection.displayScale;
    if (scale <= 0) scale = UIScreen.mainScreen.scale;
    C27GlassSpec spec;
    const BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    if (!self.window || !C27MakeSpec(self.bounds.size, _glassCornerRadius, scale, dark, &spec)) {
        if (_activeRequest)
            atomic_store_explicit(&_activeRequest->cancelled, true, memory_order_relaxed);
        _desiredKey = nil;
        _attemptedKey = nil;
        // Hold the last valid Light + rim + shadow composite through transient
        // zero/invalid bounds generated by the native resize animator.
        if (self.window || !_ready) [self c27Revoke];
        return;
    }
    spec.continuous = _glassContinuousCorners &&
                      C27GlassShouldUseContinuous(spec.width, spec.height, spec.radius);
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
    NSString *key = C27SpecKey(spec);
    _desiredSpec = spec;
    if (![_desiredKey isEqualToString:key]) {
        _desiredKey = key;
        _attemptedKey = nil;
        _lastChange = CFAbsoluteTimeGetCurrent();
        if (_activeRequest)
            atomic_store_explicit(&_activeRequest->cancelled, true, memory_order_relaxed);
    }
    if ([_installedKey isEqualToString:key] && _installedRaster) {
        /* Bounds-origin/position changes reuse full pixels; once settled,
         * never leave a compact transition sprite masking the real full SDF. */
        if (!_installedCompact) {
            [self c27Install:_installedRaster spec:spec key:key];
            return;
        }
        if (_followingTransition) {
            [self c27RetargetRaster:spec];
            return;
        }
    }
    C27GlassRaster *cached = C27LookupCachedRaster(key);
    if (cached) {
        [self c27Install:cached spec:spec key:key];
        return;
    }
    BOOL sameGeometry = _installedRaster &&
        fabs(_installedSpec.width - spec.width) < 0.01 &&
        fabs(_installedSpec.height - spec.height) < 0.01 &&
        fabs(_installedSpec.radius - spec.radius) < 0.01 &&
        _installedSpec.continuous == spec.continuous &&
        _installedSpec.scale == spec.scale;
    if (_installedRaster) [self c27RetargetRaster:spec];
    else [self c27Preview:spec];
    [self c27SetReady:YES];
    [self c27ScheduleImmediate:(!_installedRaster || sameGeometry)];
}

// The global LRU is lock-protected. Render only the small optical sprite on
// an active transition, without blocking the main thread when a live raster is
// already on screen. No lower sampling scale or weaker vector glow/shadow is substituted.
- (BOOL)c27InstallCompact:(C27GlassSpec)target key:(NSString *)key {
    C27GlassSpec source=target;
    const double capR=C27GlassContinuousCapRadius(target.radius,target.continuous);
    source.width=C27GlassCompactExtent(target.width,capR,target.scale,target.shadowScale);
    source.height=C27GlassCompactExtent(target.height,capR,target.scale,target.shadowScale);
    source.edgeWidth=(size_t)ceil((source.width+2*C27EdgeMargin)*source.scale);
    source.edgeHeight=(size_t)ceil((source.height+2*C27EdgeMargin)*source.scale);
    source.shadowWidth=(size_t)ceil((source.width+2*C27ShadowMargin)*source.shadowScale);
    source.shadowHeight=(size_t)ceil((source.height+2*C27ShadowMargin)*source.shadowScale);
    C27GlassRequest *request=[C27GlassRequest new];
    request.spec=source; request.key=C27SpecKey(source);
    C27GlassRaster *raster=C27LookupCachedRaster(request.key);
    if (!raster && _installedRaster) {
        [self c27RetargetRaster:target];
        [self c27SetReady:YES];
        if (![_activeRequest.key isEqualToString:request.key]) {
            if (_activeRequest)
                atomic_store_explicit(&_activeRequest->cancelled, true, memory_order_relaxed);
            _activeRequest=request;
            __weak C27GlassView *weakSelf=self;
            dispatch_async(C27RasterQueue(), ^{
                @autoreleasepool {
                    C27GlassRaster *built=C27CachedRaster(request);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        C27GlassView *view=weakSelf;
                        if (!view || view->_activeRequest!=request) return;
                        view->_activeRequest=nil;
                        if (C27Cancelled(request) || !built || !view.window || !view->_followingTransition) return;
                        C27GlassSpec currentTarget=view->_desiredSpec;
                        NSString *currentKey=view->_desiredKey;
                        [CATransaction begin]; [CATransaction setDisableActions:YES];
                        view->_desiredKey=request.key;
                        [view c27Install:built spec:request.spec key:request.key];
                        view->_desiredKey=currentKey; view->_desiredSpec=currentTarget;
                        view->_installedCompact=YES; view->_installedKey=currentKey;
                        [view c27RetargetRaster:currentTarget];
                        [CATransaction commit];
                    });
                }
            });
        }
        return YES;
    }
    if (!raster) raster=C27CachedRaster(request);
    if (!raster) return NO;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    _desiredKey=request.key;
    [self c27Install:raster spec:source key:request.key];
    _desiredKey=key; _desiredSpec=target;
    _installedCompact=YES; _installedKey=key;
    [self c27RetargetRaster:target];
    [CATransaction commit];
    return YES;
}

- (void)c27LayoutTints:(CGRect)body radius:(CGFloat)radius {
    const CALayerCornerCurve curve = _desiredSpec.continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
    C27LayoutGaussianBackdrop(_gaussianLayer,body,radius);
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
    if (_transitionShadowLayer) {
        if (!CGRectEqualToRect(_transitionShadowLayer.frame,body)) _transitionShadowLayer.frame=body;
        if (fabs(_transitionShadowLayer.cornerRadius-radius)>1e-4) _transitionShadowLayer.cornerRadius=radius;
        if (_transitionShadowLayer.cornerCurve!=curve) _transitionShadowLayer.cornerCurve=curve;
    }
    if (_transitionShadeLayer) {
        // Exact C27EvaluateEdge outer shade band: [0..2.8px / scale] outside body.
        // Inner band aligns outer edge to +1.4px / scale and extends to -0.35px / scale
        // so the d=0 anti-aliased boundary matches true SDF with zero luminance step.
        const CGFloat effScale = _desiredSpec.scale > 0.5 ? _desiredSpec.scale : 3.0;
        const CGFloat invScale = 1.0 / effScale;
        const CGFloat shadeOutset = 2.8 * invScale;
        const CGFloat shadeHalf = 1.4 * invScale;
        CGRect shadeFrame = CGRectInset(body, -shadeOutset, -shadeOutset);
        CGFloat shadeRadius = radius + shadeOutset;
        if (!CGRectEqualToRect(_transitionShadeLayer.frame,shadeFrame)) _transitionShadeLayer.frame=shadeFrame;
        if (fabs(_transitionShadeLayer.cornerRadius-shadeRadius)>1e-4) _transitionShadeLayer.cornerRadius=shadeRadius;
        if (_transitionShadeLayer.cornerCurve!=curve) _transitionShadeLayer.cornerCurve=curve;
        if (fabs(_transitionShadeLayer.borderWidth - shadeOutset) > 1e-4) _transitionShadeLayer.borderWidth = shadeOutset;
        if (_transitionShadeInnerLayer) {
            CGRect innerFrame = CGRectMake(shadeHalf, shadeHalf,
                                           MAX(shadeFrame.size.width - 2.0 * shadeHalf, 0.0),
                                           MAX(shadeFrame.size.height - 2.0 * shadeHalf, 0.0));
            CGFloat innerShadeR = MAX(shadeRadius - shadeHalf, 0.0);
            if (!CGRectEqualToRect(_transitionShadeInnerLayer.frame,innerFrame)) _transitionShadeInnerLayer.frame=innerFrame;
            if (fabs(_transitionShadeInnerLayer.cornerRadius-innerShadeR)>1e-4) _transitionShadeInnerLayer.cornerRadius=innerShadeR;
            if (_transitionShadeInnerLayer.cornerCurve!=curve) _transitionShadeInnerLayer.cornerCurve=curve;
            if (fabs(_transitionShadeInnerLayer.borderWidth - shadeHalf) > 1e-4) _transitionShadeInnerLayer.borderWidth = shadeHalf;
        }
        if (_transitionShadeMask) {
            CGRect maskBounds=CGRectMake(0,0,shadeFrame.size.width,shadeFrame.size.height);
            if (!CGRectEqualToRect(_transitionShadeMask.frame,maskBounds)) _transitionShadeMask.frame=maskBounds;
            CGFloat f = (shadeFrame.size.width > 1.0 && shadeRadius > 0.0)
                ? MIN(shadeRadius / shadeFrame.size.width, 0.49) : 0.08;
            _transitionShadeMask.locations = @[
                @(0.0), @(0.06 * f), @(0.16 * f), @(0.30 * f), @(0.48 * f),
                @(1.0 - 0.48 * f), @(1.0 - 0.30 * f), @(1.0 - 0.16 * f), @(1.0 - 0.06 * f), @(1.0)
            ];
        }
    }
    if (_transitionRimGroup) {
        const CGFloat effScale = _desiredSpec.scale > 0.5 ? _desiredSpec.scale : 3.0;
        const CGFloat invScale = 1.0 / effScale;
        const BOOL dark = _desiredSpec.dark;
        if (!CGRectEqualToRect(_transitionRimGroup.frame,body)) _transitionRimGroup.frame=body;
        CGRect localBounds=CGRectMake(0,0,body.size.width,body.size.height);
        if (_transitionRimMask) {
            if (!CGRectEqualToRect(_transitionRimMask.frame,localBounds))
                _transitionRimMask.frame=localBounds;
            CGFloat g = (body.size.height > 1.0 && radius > 0.0)
                ? MIN(radius / body.size.height, 0.49) : 0.08;
            CGFloat tFlat = (body.size.height > 1.0) ? MIN(2.2 / body.size.height, 0.16 * g) : 0.01;
            CGFloat span = MAX(g - tFlat, 0.001);
            _transitionRimMask.locations = @[
                @(0.0), @(tFlat), @(tFlat + 0.32 * span), @(tFlat + 0.68 * span), @(g),
                @(1.0 - g), @(1.0 - (tFlat + 0.68 * span)), @(1.0 - (tFlat + 0.32 * span)), @(1.0 - tFlat), @(1.0)
            ];
        }
        CALayer *rims[5]={_transitionTailGlowLayer,_transitionOuterBloomLayer,_transitionInnerGlowLayer,_transitionMidGlowLayer,_transitionRimLayer};
        const CGFloat widths[5]={
            (dark ? 20.35 : 12.53) * invScale,
            (dark ? 10.05 : 7.06) * invScale,
            (dark ? 4.34 : 4.16) * invScale,
            (dark ? 3.08 : 2.86) * invScale,
            (dark ? 1.58 : 1.55) * invScale
        };
        for (NSUInteger i=0;i<5;i++) {
            CALayer *rl=rims[i];
            if (!rl) continue;
            if (!CGRectEqualToRect(rl.frame,localBounds)) rl.frame=localBounds;
            if (fabs(rl.cornerRadius-radius)>1e-4) rl.cornerRadius=radius;
            if (rl.cornerCurve!=curve) rl.cornerCurve=curve;
            if (fabs(rl.borderWidth-widths[i])>1e-4) rl.borderWidth=widths[i];
        }
    } else if (_transitionRimLayer) {
        if (!CGRectEqualToRect(_transitionRimLayer.frame,body)) _transitionRimLayer.frame=body;
        if (fabs(_transitionRimLayer.cornerRadius-radius)>1e-4) _transitionRimLayer.cornerRadius=radius;
        if (_transitionRimLayer.cornerCurve!=curve) _transitionRimLayer.cornerCurve=curve;
        if (_transitionRimMask) {
            CGRect maskBounds=CGRectMake(0,0,body.size.width,body.size.height);
            if (!CGRectEqualToRect(_transitionRimMask.frame,maskBounds)) _transitionRimMask.frame=maskBounds;
        }
    }
    if (!_followingTransition && !_nativeClockKeys.count) {
        if (_transitionRimMask.locations.count == 10) _committedRimMaskLocations = _transitionRimMask.locations;
        if (_transitionShadeMask.locations.count == 10) _committedShadeMaskLocations = _transitionShadeMask.locations;
        if (_desiredSpec.scale > 0.5) _committedTransitionScale = _desiredSpec.scale;
    }
}

/* Reuse all three effects through resize AND final-raster preparation.
 * Nine-slice only the central region, not the entire bitmap: straight rim
 * thickness and shadow falloff no longer pulse with the animation scale. */
- (void)c27RetargetRaster:(C27GlassSpec)s {
    C27GlassSpec old=_installedSpec;
    CGPoint origin=self.bounds.origin;
    CGRect body=CGRectMake(origin.x+C27BodyInset,origin.y+C27BodyInset,
                          s.width-2*C27BodyInset,s.height-2*C27BodyInset);
    const CGFloat innerRadius=MAX(s.radius-C27BodyInset,0);
    const CALayerCornerCurve curve=s.continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!CGRectEqualToRect(_material.frame,body)) _material.frame=body;
    if (fabs(_material.layer.cornerRadius-innerRadius)>1e-4) _material.layer.cornerRadius=innerRadius;
    if (_material.layer.cornerCurve!=curve) _material.layer.cornerCurve=curve;
    if (_material.hidden) _material.hidden=NO;
    [self c27LayoutTints:body radius:_material.layer.cornerRadius];
    const double capRadius=C27GlassContinuousCapRadius(old.radius,old.continuous);
    double x=C27GlassStretchInset(old.width,capRadius,C27EdgeMargin,old.scale);
    double y=C27GlassStretchInset(old.height,capRadius,C27EdgeMargin,old.scale);
    CGRect edgeCenter=CGRectMake(x,y,1-2*x,1-2*y);
    if (!CGRectEqualToRect(_shadeLayer.contentsCenter,edgeCenter)) _shadeLayer.contentsCenter=edgeCenter;
    if (!CGRectEqualToRect(_glowLayer.contentsCenter,edgeCenter)) _glowLayer.contentsCenter=edgeCenter;
    CGRect edges=CGRectMake(origin.x-C27EdgeMargin,origin.y-C27EdgeMargin,
                           s.width+2*C27EdgeMargin,s.height+2*C27EdgeMargin);
    if (!CGRectEqualToRect(_shadeLayer.frame,edges)) _shadeLayer.frame=edges;
    if (!CGRectEqualToRect(_glowLayer.frame,edges)) _glowLayer.frame=edges;
    x=MIN((capRadius+12+C27ShadowMargin)/(old.width+2*C27ShadowMargin),
          0.5-0.5/MAX(old.shadowWidth,1));
    y=MIN((capRadius+12+C27ShadowMargin)/(old.height+2*C27ShadowMargin),
          0.5-0.5/MAX(old.shadowHeight,1));
    CGRect shadowCenter=CGRectMake(x,y,1-2*x,1-2*y);
    if (!CGRectEqualToRect(_shadowLayer.contentsCenter,shadowCenter)) _shadowLayer.contentsCenter=shadowCenter;
    CGRect shadowFrame=CGRectMake(origin.x-C27ShadowMargin,origin.y-C27ShadowMargin,
                                  s.width+2*C27ShadowMargin,s.height+2*C27ShadowMargin);
    if (!CGRectEqualToRect(_shadowLayer.frame,shadowFrame)) _shadowLayer.frame=shadowFrame;
    if (!_resizeRim.hidden || !_resizeShadow.hidden) _resizeRim.hidden=_resizeShadow.hidden=YES;
    if (_shadowLayer.hidden || _shadeLayer.hidden || _glowLayer.hidden)
        _shadowLayer.hidden=_shadeLayer.hidden=_glowLayer.hidden=NO;
    [CATransaction commit];
}

/* First-ever mount only: preserve native fallback until a raster is ready. */
- (void)c27Preview:(C27GlassSpec)s {
    const CGRect outer=self.bounds;
    const CGRect body=CGRectMake(outer.origin.x+C27BodyInset,outer.origin.y+C27BodyInset,
                              s.width-2*C27BodyInset,s.height-2*C27BodyInset);
    const CGFloat innerRadius=MAX(s.radius-C27BodyInset,0);
    const CALayerCornerCurve curve=s.continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _material.frame=body;
    _material.layer.cornerRadius=innerRadius;
    _material.layer.cornerCurve=curve;
    _material.hidden=NO;
    [self c27LayoutTints:body radius:innerRadius];
    _shadowLayer.hidden=_shadeLayer.hidden=_glowLayer.hidden=YES;
    _resizeShadow.frame=self.layer.bounds;
    _resizeRim.frame=self.layer.bounds;
    CGRect contour=(CGRect){CGPointZero,outer.size};
    CGFloat outerR=MIN(s.radius, MIN(contour.size.width, contour.size.height) * 0.5);
    CGRect innerRect=CGRectInset(contour,C27BodyInset,C27BodyInset);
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
- (void)c27Schedule {
    [self c27ScheduleImmediate:NO];
}

- (void)c27ScheduleImmediate:(BOOL)immediate {
    if (_flushScheduled || _activeRequest || !_desiredKey || !self.window ||
        [_attemptedKey isEqualToString:_desiredKey]) return;
    if (immediate) {
        [self c27FlushNow:YES];
        return;
    }
    _flushScheduled = YES;
    const double delay = MAX(0, 0.12 - (CFAbsoluteTimeGetCurrent() - _lastChange));
    __weak C27GlassView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        C27GlassView *view = weakSelf;
        if (!view) return;
        view->_flushScheduled = NO;
        [view c27FlushNow:NO];
    });
}

- (void)c27Flush {
    [self c27FlushNow:NO];
}

- (void)c27FlushNow:(BOOL)immediate {
    if (!self.window || !_desiredKey || _activeRequest ||
        [_attemptedKey isEqualToString:_desiredKey]) return;
    if (!immediate && CFAbsoluteTimeGetCurrent() - _lastChange < 0.12) {
        [self c27ScheduleImmediate:NO];
        return;
    }
    C27GlassRequest *request = [C27GlassRequest new];
    request.spec = _desiredSpec;
    request.key = _desiredKey;
    _attemptedKey = request.key;
    _activeRequest = request;
    __weak C27GlassView *weakSelf = self;
    dispatch_async(C27RasterQueue(), ^{
        @autoreleasepool {
            C27GlassRaster *raster = C27CachedRaster(request);
            dispatch_async(dispatch_get_main_queue(), ^{
                C27GlassView *view = weakSelf;
                if (!view || view->_activeRequest != request) return;
                view->_activeRequest = nil;
                const BOOL cancelled = C27Cancelled(request);
                if ((cancelled || !view.window) && [view->_attemptedKey isEqualToString:request.key])
                    view->_attemptedKey = nil;
                if (!cancelled && raster && view.window &&
                    [view->_desiredKey isEqualToString:request.key]) {
                    [view c27Install:raster spec:request.spec key:request.key];
                } else if (!cancelled && !raster && [view->_desiredKey isEqualToString:request.key]) {
                    [view c27Revoke];
                }
                /* Allocation failure returns to the native material. */
                [view c27ScheduleImmediate:NO];
            });
        }
    });
}

- (void)c27Install:(C27GlassRaster *)raster spec:(C27GlassSpec)s key:(NSString *)key {
    if (!raster || !raster->shade || !raster->glow || !raster->shadow ||
        !_material || !_material.effect || _material.superview != self ||
        _shadowLayer.superlayer != self.layer || _shadeLayer.superlayer != self.layer ||
        _glowLayer.superlayer != self.layer || !self.window ||
        ![_desiredKey isEqualToString:key]) {
        if (!self.window && [_attemptedKey isEqualToString:key]) _attemptedKey = nil;
        [self c27Revoke];
        return;
    }
    const CGPoint origin = self.bounds.origin;
    const CGRect body = CGRectMake(origin.x + C27BodyInset, origin.y + C27BodyInset,
                     s.width - 2 * C27BodyInset, s.height - 2 * C27BodyInset);
    const CGFloat innerRadius = MAX(s.radius - C27BodyInset, 0);
    const CALayerCornerCurve curve = s.continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!CGRectEqualToRect(_material.frame, body)) _material.frame = body;
    if (fabs(_material.layer.cornerRadius - innerRadius) > 1e-4) _material.layer.cornerRadius = innerRadius;
    if (_material.layer.cornerCurve != curve) _material.layer.cornerCurve = curve;
    [self c27LayoutTints:body radius:_material.layer.cornerRadius];
    /* No stretching: frames are the exact raster pixel dimensions / scale. */
    const CGRect edges = CGRectMake(origin.x - C27EdgeMargin, origin.y - C27EdgeMargin,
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
    const CGRect shadowFrame = CGRectMake(origin.x - C27ShadowMargin, origin.y - C27ShadowMargin,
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
    [self c27SyncBackdropActive];
    [CATransaction commit];
    _installedRaster = raster;
    _installedCompact = NO;
    _installedKey = key;
    _installedSpec = s;
    _installedBounds = self.bounds;
    if (_nativeClockKeys.count) {
        [self c27RetargetRaster:s];
    } else if (!_followingTransition && _transitionRimActive) {
        [self c27SetTransitionRimActive:NO animated:YES];
    }
    /* Full-layer atomic installation precedes the observable readiness event.
     * This means configured, not a promise about compositor presentation time. */
    [self c27SetReady:YES];
}

#include "C27GlassNativeClock.inc"

- (void)dealloc {
    if (_activeRequest)
        atomic_store_explicit(&_activeRequest->cancelled, true, memory_order_relaxed);
}

@end
