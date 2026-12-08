#ifndef C18_GLASS_MATH_H
#define C18_GLASS_MATH_H

/* Pure C99 geometry; distances and coordinates must use the same units.
 * All static functions are defined before their first call. */
#include <math.h>

typedef struct {
    double distance;                 /* negative inside */
    double normalX, normalY;         /* outward unit normal */
} C18GlassSDF;

static inline double C18GlassClamp(double x, double lo, double hi) {
    return fmin(fmax(x, lo), hi);
}

/* Centered axis-aligned rounded rectangle. Half extents must be positive.
 * At medial-axis ties a deterministic valid nearest-boundary normal is used.
 * Unlike the capsule-only formula this handles either aspect ratio and r=0. */
static inline C18GlassSDF C18GlassRoundedRectSDF(double x, double y,
                                               double halfWidth,
                                               double halfHeight,
                                               double radius) {
    C18GlassSDF result = { INFINITY, 0.0, 0.0 };
    if (!isfinite(x) || !isfinite(y) || !isfinite(halfWidth) ||
        !isfinite(halfHeight) || !isfinite(radius) ||
        halfWidth <= 0.0 || halfHeight <= 0.0) return result;
    radius = C18GlassClamp(radius, 0.0, fmin(halfWidth, halfHeight));
    const double qx = fabs(x) - (halfWidth - radius);
    const double qy = fabs(y) - (halfHeight - radius);
    const double ox = fmax(qx, 0.0), oy = fmax(qy, 0.0);
    const double length = hypot(ox, oy);
    const double sx = x < 0.0 ? -1.0 : 1.0;
    const double sy = y < 0.0 ? -1.0 : 1.0;
    result.distance = length + fmin(fmax(qx, qy), 0.0) - radius;
    if (length > 0.0) {
        result.normalX = sx * ox / length;
        result.normalY = sy * oy / length;
    } else if (qx > qy) {
        result.normalX = sx;
    } else {
        result.normalY = sy;
    }
    return result;
}

/* Classify exactly straight SDF regions using the SAME clamped-radius qx/qy
 * as C18GlassRoundedRectSDF. 1 depends only on x, 2 only on y, 0 is a corner.
 * Preserve the SDF's strict x tie-break; do not quantize coordinates or infer
 * symmetry from rounded pixel positions. */
static inline unsigned C18GlassRoundedRectAxis(double qx, double qy) {
    if (qy <= 0.0 && qx > qy) return 1;
    if (qx <= 0.0 && qy >= qx) return 2;
    return 0;
}

/* Exact area of the inside half-plane through a unit square pixel.
 * distance is in PIXELS; normals are normalized defensively. This is the
 * reference ngRimCoverage formula, including axis-aligned/zero-normal guards. */
static inline double C18GlassRimCoverage(double distance,
                                         double normalX, double normalY) {
    if (isnan(distance)) return 0.0;
    if (!isfinite(distance)) return distance < 0.0 ? 1.0 : 0.0;
    const double length = hypot(normalX, normalY);
    if (!isfinite(length) || length <= 1e-12)
        return distance < 0.0 ? 1.0 : (distance > 0.0 ? 0.0 : 0.5);
    const double nx = fabs(normalX / length), ny = fabs(normalY / length);
    const double major = fmax(nx, ny), minor = fmin(nx, ny);
    const double outer = (major + minor) * 0.5;
    const double offset = fabs(distance);
    if (offset >= outer) return distance < 0.0 ? 1.0 : 0.0;
    if (offset <= (major - minor) * 0.5 || minor < 0.0001)
        return C18GlassClamp(0.5 - distance / major, 0.0, 1.0);
    const double tail = outer - offset;
    const double area = tail * tail / (2.0 * major * minor);
    return C18GlassClamp(distance < 0.0 ? 1.0 - area : area, 0.0, 1.0);
}

/* Keep the largest raster under the pixel budget without changing the view's
 * point geometry. Leave a pixel of headroom for rounding at each edge. */
static inline double C18GlassRasterScale(double width, double height, double margin,
                                        double preferred, double sideLimit, double pixelLimit) {
    if (!isfinite(width) || !isfinite(height) || !isfinite(margin) ||
        !isfinite(preferred) || width<=0 || height<=0 || margin<0 || preferred<=0) return 0;
    double w=width+2*margin+4, h=height+2*margin+4;
    return fmin(preferred,fmin((sideLimit-8)/fmax(w,h),sqrt((pixelLimit-8192)/(w*h))));
}

/* Two compositor samples are required after native completion. */
static inline unsigned C18GlassSettledFrames(unsigned frames, int eligible, int moving) {
    return eligible && !moving ? (frames<2 ? frames+1 : 2) : 0;
}

/* A transition sprite needs the corners and the complete 150-pixel shade
 * falloff, not the potentially huge empty middle of the target. Use the SAME
 * radius and sampling scales as the target; never stretch an old radius. */
static inline double C18GlassCompactExtent(double extent, double radius,
                                           double scale, double shadowScale) {
    if (!isfinite(extent) || !isfinite(radius) || !isfinite(scale) ||
        !isfinite(shadowScale) || extent<=0 || scale<=0 || shadowScale<=0) return 0;
    double cap=fmax(fmax(radius,152/scale),radius+12);
    return fmin(extent,2*cap+2/fmin(scale,shadowScale));
}

/* Normalized cap inset: preserve corner and falloff pixels when a cached
 * raster is retargeted. Always leave at least one source pixel stretchable. */
static inline double C18GlassStretchInset(double extent, double radius,
                                         double margin, double scale) {
    if (!isfinite(extent) || !isfinite(radius) || !isfinite(margin) ||
        !isfinite(scale) || extent<=0 || margin<0 || scale<=0) return 0;
    double total=extent+2*margin;
    double cap=fmax(fmax(radius,0),152/scale)+margin;
    return C18GlassClamp(fmin(cap,(total-1/scale)*0.5)/total,0,0.5);
}

#endif
