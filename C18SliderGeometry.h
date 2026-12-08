#ifndef C18_SLIDER_GEOMETRY_H
#define C18_SLIDER_GEOMETRY_H
#include <math.h>

typedef struct { double x, y; } C18SliderPoint;
typedef struct { double width, height; } C18SliderSize;
typedef struct { double a, b, c, d; } C18SliderAffine;

/* Fit an affine map from layer-local bounds to points sampled in the actual
 * destination-parent coordinate system. Reject perspective/non-affine samples. */
static inline int C18SliderFitAffine(C18SliderPoint p0, C18SliderPoint p1,
                                     C18SliderPoint p2, C18SliderPoint p3,
                                     C18SliderSize size, C18SliderPoint anchor,
                                     C18SliderAffine *out, C18SliderPoint *position) {
    if (!out || !position || !isfinite(size.width) || !isfinite(size.height) ||
        size.width <= 0.0 || size.height <= 0.0) return 0;
    const C18SliderPoint points[4] = {p0,p1,p2,p3};
    for (unsigned i=0;i<4;i++)
        if (!isfinite(points[i].x) || !isfinite(points[i].y)) return 0;
    if (!isfinite(anchor.x) || !isfinite(anchor.y)) return 0;
    const double a=(p1.x-p0.x)/size.width;
    const double b=(p1.y-p0.y)/size.width;
    const double c=(p2.x-p0.x)/size.height;
    const double d=(p2.y-p0.y)/size.height;
    const double predictedX=p0.x+(p1.x-p0.x)+(p2.x-p0.x);
    const double predictedY=p0.y+(p1.y-p0.y)+(p2.y-p0.y);
    if (!isfinite(a)||!isfinite(b)||!isfinite(c)||!isfinite(d) ||
        hypot(predictedX-p3.x,predictedY-p3.y)>0.75) return 0;
    const double ax=anchor.x*size.width, ay=anchor.y*size.height;
    *out=(C18SliderAffine){a,b,c,d};
    *position=(C18SliderPoint){p0.x+a*ax+c*ay,p0.y+b*ax+d*ay};
    return isfinite(position->x)&&isfinite(position->y);
}
#endif
