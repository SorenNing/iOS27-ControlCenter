#ifndef C27_GLASS_MATH_H
#define C27_GLASS_MATH_H

/* Pure C99 geometry; distances and coordinates must use the same units.
 * All static functions are defined before their first call. */
#include <math.h>
#include <stddef.h>

typedef struct {
    double distance;                 /* negative inside */
    double normalX, normalY;         /* outward unit normal */
} C27GlassSDF;

static inline double C27GlassClamp(double x, double lo, double hi) {
    return fmin(fmax(x, lo), hi);
}

/* Centered axis-aligned rounded rectangle. Half extents must be positive.
 * At medial-axis ties a deterministic valid nearest-boundary normal is used.
 * Unlike the capsule-only formula this handles either aspect ratio and r=0. */
static inline C27GlassSDF C27GlassRoundedRectSDF(double x, double y,
                                               double halfWidth,
                                               double halfHeight,
                                               double radius) {
    C27GlassSDF result = { INFINITY, 0.0, 0.0 };
    if (!isfinite(x) || !isfinite(y) || !isfinite(halfWidth) ||
        !isfinite(halfHeight) || !isfinite(radius) ||
        halfWidth <= 0.0 || halfHeight <= 0.0) return result;
    radius = C27GlassClamp(radius, 0.0, fmin(halfWidth, halfHeight));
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
 * as C27GlassRoundedRectSDF. 1 depends only on x, 2 only on y, 0 is a corner.
 * Preserve the SDF's strict x tie-break; do not quantize coordinates or infer
 * symmetry from rounded pixel positions. */
static inline unsigned C27GlassRoundedRectAxis(double qx, double qy) {
    if (qy <= 0.0 && qx > qy) return 1;
    if (qx <= 0.0 && qy >= qx) return 2;
    return 0;
}

/* Exact area of the inside half-plane through a unit square pixel.
 * distance is in PIXELS; normals are normalized defensively. This is the
 * reference ngRimCoverage formula, including axis-aligned/zero-normal guards. */
static inline double C27GlassRimCoverage(double distance,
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
        return C27GlassClamp(0.5 - distance / major, 0.0, 1.0);
    const double tail = outer - offset;
    const double area = tail * tail / (2.0 * major * minor);
    return C27GlassClamp(distance < 0.0 ? 1.0 - area : area, 0.0, 1.0);
}

/* Keep the largest raster under the pixel budget without changing the view's
 * point geometry. Leave a pixel of headroom for rounding at each edge. */
static inline double C27GlassRasterScale(double width, double height, double margin,
                                        double preferred, double sideLimit, double pixelLimit) {
    if (!isfinite(width) || !isfinite(height) || !isfinite(margin) ||
        !isfinite(preferred) || width<=0 || height<=0 || margin<0 || preferred<=0) return 0;
    double w=width+2*margin+4, h=height+2*margin+4;
    return fmin(preferred,fmin((sideLimit-8)/fmax(w,h),sqrt((pixelLimit-8192)/(w*h))));
}

/* Two compositor samples are required after native completion. */
static inline unsigned C27GlassSettledFrames(unsigned frames, int eligible, int moving) {
    return eligible && !moving ? (frames<2 ? frames+1 : 2) : 0;
}

/* A transition sprite needs the corners and the complete 150-pixel shade
 * falloff, not the potentially huge empty middle of the target. Use the SAME
 * radius and sampling scales as the target; never stretch an old radius. */
static inline double C27GlassCompactExtent(double extent, double radius,
                                           double scale, double shadowScale) {
    if (!isfinite(extent) || !isfinite(radius) || !isfinite(scale) ||
        !isfinite(shadowScale) || extent<=0 || scale<=0 || shadowScale<=0) return 0;
    double cap=fmax(fmax(radius,152/scale),radius+12);
    return fmin(extent,2*cap+2/fmin(scale,shadowScale));
}

/* Normalized cap inset: preserve corner and falloff pixels when a cached
 * raster is retargeted. Always leave at least one source pixel stretchable. */
static inline double C27GlassStretchInset(double extent, double radius,
                                         double margin, double scale) {
    if (!isfinite(extent) || !isfinite(radius) || !isfinite(margin) ||
        !isfinite(scale) || extent<=0 || margin<0 || scale<=0) return 0;
    double total=extent+2*margin;
    double cap=fmax(fmax(radius,0),152/scale)+margin;
    return C27GlassClamp(fmin(cap,(total-1/scale)*0.5)/total,0,0.5);
}

/* Apple iOS kCACornerCurveContinuous (UIKit/QuartzCore G2 continuous corner)
 * exact normalized contour in the corner quadrant (box vertex at (0,0),
 * interior in +u, +v, nominal radius r=1):
 *   Straight edge -> Cubic Bezier 1 (P0..P3) -> Circular Arc (ARC_C, ARC_R)
 *   -> Mirrored Cubic Bezier 2 -> Straight edge.
 * G2 curvature matches at P3 to 5 decimals (Arc R = 0.949998 vs Bezier 0.950007). */
static const double C27GlassContinuousExtentRatio = 1.52866483;

static inline int C27GlassShouldUseContinuous(double width, double height,
                                              double radius) {
    if (!isfinite(width) || !isfinite(height) || !isfinite(radius)) return 0;
    if (width <= 2.0 || height <= 2.0 || radius <= 0.5) return 0;
    return (radius * C27GlassContinuousExtentRatio <= fmin(width, height) * 0.5 + 1e-6) ? 1 : 0;
}

static inline double C27GlassContinuousCapRadius(double radius, int continuous) {
    if (!isfinite(radius) || radius <= 0.0) return 0.0;
    return continuous ? radius * C27GlassContinuousExtentRatio : radius;
}

static inline void C27GlassContBezierEval(double t, double *bx, double *by,
                                          double *dx, double *dy,
                                          double *ddx, double *ddy) {
    static const double p0y = 1.52866483, p1y = 1.08849323;
    static const double p2y = 0.86840689, p3x = 0.06549600, p3y = 0.66993427;
    const double u = 1.0 - t;
    const double u2 = u * u, t2 = t * t;
    if (bx) *bx = t2 * t * p3x;
    if (by) *by = u2 * u * p0y + 3.0 * u2 * t * p1y + 3.0 * u * t2 * p2y + t2 * t * p3y;
    if (dx) *dx = 3.0 * t2 * p3x;
    if (dy) *dy = 3.0 * (u2 * (p1y - p0y) + 2.0 * u * t * (p2y - p1y) + t2 * (p3y - p2y));
    if (ddx) *ddx = 6.0 * t * p3x;
    if (ddy) *ddy = 6.0 * (u * (p2y - 2.0 * p1y + p0y) + t * (p3y - 2.0 * p2y + p1y));
}

/* Exact horizontal inset u(v) from the box edge at distance v from top/bottom
 * edge for Apple's kCACornerCurveContinuous corner (0 <= v <= 1.52866483*r). */
static inline double C27GlassContinuousCornerInset(double distFromEdge,
                                                   double radius) {
    static const double p0y = 1.52866483, p3x = 0.06549600, p3y = 0.66993427;
    static const double arcC = 0.967642447206024, arcR = 0.949997952246017;
    if (!isfinite(distFromEdge) || !isfinite(radius) || radius <= 0.0) return 0.0;
    const double vn = distFromEdge / radius;
    if (vn >= p0y) return 0.0;
    if (vn <= 0.0) return p0y * radius;
    if (vn >= p3y) {
        double t = C27GlassClamp((p0y - vn) / (p0y - p3y), 0.0, 1.0);
        for (int it = 0; it < 5; ++it) {
            double y = 0.0, dy = 0.0;
            C27GlassContBezierEval(t, NULL, &y, NULL, &dy, NULL, NULL);
            if (fabs(dy) < 1e-12) break;
            t = C27GlassClamp(t - (y - vn) / dy, 0.0, 1.0);
        }
        double x = 0.0;
        C27GlassContBezierEval(t, &x, NULL, NULL, NULL, NULL, NULL);
        return x * radius;
    }
    if (vn >= p3x) {
        const double d = arcC - vn;
        return (arcC - sqrt(fmax(arcR * arcR - d * d, 0.0))) * radius;
    }
    const double t = cbrt(fmax(vn, 0.0) / p3x);
    double y = 0.0;
    C27GlassContBezierEval(t, NULL, &y, NULL, NULL, NULL, NULL);
    return y * radius;
}

/* Exact SDF for Apple's kCACornerCurveContinuous rounded rectangle.
 * Uses exact Voronoi circular-arc fast path + 9-sample L1 Bezier LUT + 3-step
 * Newton refinement for identical precision at a fraction of the CPU cost.
 * Falls back cleanly to C27GlassRoundedRectSDF when radius approaches a
 * half-side capsule/circle (r * 1.528665 > min(halfW, halfH)). */
static inline C27GlassSDF C27GlassContinuousRectSDF(double x, double y,
                                                    double halfWidth,
                                                    double halfHeight,
                                                    double radius) {
    static const double p0y = 1.52866483, p3x = 0.06549600, p3y = 0.66993427;
    static const double arcC = 0.967642447206024, arcR = 0.949997952246017;
    static const double diagXY = 0.295890878541357; /* arcC - arcR / sqrt(2) */
    static const double p3vx = 0.06549600 - 0.967642447206024;
    static const double p3vy = 0.66993427 - 0.967642447206024;
    static const double lutX[9] = {
        0.0000000000, 0.0001279219, 0.0010233750, 0.0034538906,
        0.0081870000, 0.0159902344, 0.0276311250, 0.0438772031,
        0.0654960000
    };
    static const double lutY[9] = {
        1.5286648300, 1.3770520463, 1.2498996250, 1.1407480219,
        1.0431376925, 0.9506090925, 0.8567026775, 0.7549589031,
        0.6699342700
    };
    if (!isfinite(x) || !isfinite(y) || !isfinite(halfWidth) ||
        !isfinite(halfHeight) || !isfinite(radius) ||
        halfWidth <= 0.0 || halfHeight <= 0.0) {
        C27GlassSDF bad = { INFINITY, 0.0, 0.0 };
        return bad;
    }
    if (!C27GlassShouldUseContinuous(halfWidth * 2.0, halfHeight * 2.0, radius)) {
        return C27GlassRoundedRectSDF(x, y, halfWidth, halfHeight, radius);
    }
    const double sx = x < 0.0 ? -1.0 : 1.0;
    const double sy = y < 0.0 ? -1.0 : 1.0;
    const double u = halfWidth - fabs(x);
    const double v = halfHeight - fabs(y);
    const double extent = radius * p0y;
    const double qx = extent - u; /* >0 inside corner band along x */
    const double qy = extent - v; /* >0 inside corner band along y */
    /* Straight edge regions: exact match to C27GlassRoundedRectAxis(qx, qy). */
    if (qy <= 0.0 && qx > qy) {
        C27GlassSDF r = { -u, sx, 0.0 };
        return r;
    }
    if (qx <= 0.0 && qy >= qx) {
        C27GlassSDF r = { -v, 0.0, sy };
        return r;
    }
    /* Fold symmetrically across the 45-degree corner diagonal so a <= b. */
    const int swapped = (u > v) ? 1 : 0;
    const double invR = 1.0 / radius;
    const double a = (swapped ? v : u) * invR;
    const double b = (swapped ? u : v) * invR;

    const double vx = a - arcC, vy = b - arcC;
    const double crossP3 = vx * p3vy - vy * p3vx;

    /* Fast Voronoi Sector 1: straight vertical edge above P0. */
    if (b >= p0y && a <= arcC) {
        C27GlassSDF out;
        out.distance = -a * radius;
        out.normalX = -sx * (swapped ? 0.0 : -1.0);
        out.normalY = -sy * (swapped ? -1.0 : 0.0);
        return out;
    }
    /* Fast Voronoi Sector 2: circular arc normal cone (0 Bezier iterations). */
    if (crossP3 <= 0.0 && vx <= 0.0 && vy <= 0.0) {
        const double len = hypot(vx, vy);
        double na, nb, dist;
        if (len > 1e-12) {
            na = vx / len;
            nb = vy / len;
            dist = len - arcR;
        } else {
            na = -0.7071067811865475;
            nb = -0.7071067811865475;
            dist = -arcR;
        }
        const double nu = swapped ? nb : na;
        const double nv = swapped ? na : nb;
        C27GlassSDF out;
        out.distance = dist * radius;
        out.normalX = -sx * nu;
        out.normalY = -sy * nv;
        return out;
    }

    int inside;
    if (a <= 0.0 || b <= 0.0) {
        inside = 0;
    } else if (b >= p0y || (b >= p3y && a >= p3x)) {
        inside = 1;
    } else {
        const double insideInset = C27GlassContinuousCornerInset(b * radius, radius) * invR;
        inside = (a > insideInset) ? 1 : 0;
    }

    /* Candidate 1: straight segment (0, [p0y, inf)). */
    const double lineY = fmax(b, p0y);
    double bestPx = 0.0, bestPy = lineY;
    double bestNx = -1.0, bestNy = 0.0; /* outward normal in (a, b) space */
    double bestD2 = a * a + (b - lineY) * (b - lineY);

    /* Candidate 2: middle circular arc between P3 and (diagXY, diagXY). */
    {
        double ax, ay, anx, any;
        if (crossP3 <= 0.0 && vx + vy < 0.0) {
            const double len = hypot(vx, vy);
            if (len > 1e-12) {
                anx = vx / len;
                any = vy / len;
            } else {
                anx = -0.7071067811865475;
                any = -0.7071067811865475;
            }
            ax = arcC + arcR * anx;
            ay = arcC + arcR * any;
        } else if (crossP3 > 0.0) {
            ax = p3x; ay = p3y;
            const double len = hypot(p3vx, p3vy);
            anx = p3vx / len; any = p3vy / len;
        } else {
            ax = diagXY; ay = diagXY;
            anx = -0.7071067811865475; any = -0.7071067811865475;
        }
        const double d2 = (a - ax) * (a - ax) + (b - ay) * (b - ay);
        if (d2 < bestD2) {
            bestD2 = d2; bestPx = ax; bestPy = ay; bestNx = anx; bestNy = any;
        }
    }

    /* Candidate 3: Cubic Bezier 1 (t in [0, 1] from P0 to P3) via L1 LUT + 3 Newton steps. */
    {
        int bestK = 0;
        double minT2 = INFINITY;
        for (int k = 0; k <= 8; ++k) {
            const double dx = lutX[k] - a, dy = lutY[k] - b;
            const double d2 = dx * dx + dy * dy;
            if (d2 < minT2) { minT2 = d2; bestK = k; }
        }
        double t = (double)bestK * 0.125;
        for (int it = 0; it < 3; ++it) {
            double bx = 0.0, by = 0.0, dx = 0.0, dy = 0.0, ddx = 0.0, ddy = 0.0;
            C27GlassContBezierEval(t, &bx, &by, &dx, &dy, &ddx, &ddy);
            const double rx = bx - a, ry = by - b;
            const double f = rx * dx + ry * dy;
            const double fp = dx * dx + dy * dy + rx * ddx + ry * ddy;
            if (fp > 1e-12) {
                const double nt = C27GlassClamp(t - f / fp, 0.0, 1.0);
                if (fabs(nt - t) < 1e-10) { t = nt; break; }
                t = nt;
            } else {
                break;
            }
        }
        double bx = 0.0, by = 0.0, dx = 0.0, dy = 0.0;
        C27GlassContBezierEval(t, &bx, &by, &dx, &dy, NULL, NULL);
        const double d2 = (bx - a) * (bx - a) + (by - b) * (by - b);
        if (d2 < bestD2) {
            const double tlen = hypot(dx, dy);
            bestD2 = d2; bestPx = bx; bestPy = by;
            if (tlen > 1e-12) {
                bestNx = dy / tlen;
                bestNy = -dx / tlen;
            }
        }
    }

    const double dist = sqrt(bestD2);
    double na = bestNx, nb = bestNy;
    if (dist > 1e-9) {
        const double inv = (inside ? -1.0 : 1.0) / dist;
        na = (a - bestPx) * inv;
        nb = (b - bestPy) * inv;
    }
    const double nu = swapped ? nb : na;
    const double nv = swapped ? na : nb;
    /* Map outward normal from corner-inward (u, v) back to centered (x, y). */
    C27GlassSDF out;
    out.distance = (inside ? -dist : dist) * radius;
    out.normalX = -sx * nu;
    out.normalY = -sy * nv;
    return out;
}

#endif
