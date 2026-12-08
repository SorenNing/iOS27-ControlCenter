#ifndef C18_EDIT_HANDLE_MATH_H
#define C18_EDIT_HANDLE_MATH_H
#include <math.h>
/* Translate the real native handle by the same bottom-right delta as the
 * visible plate versus its layout wrapper. Keep native corner inset/size,
 * hit target, shape and gestures rather than cloning a decoration. */
static inline int C18EditHandleCenter(double nativeX,double nativeY,
    double wrapperMaxX,double wrapperMaxY,double plateMaxX,double plateMaxY,
    double *outX,double *outY) {
    if (!outX || !outY || !isfinite(nativeX) || !isfinite(nativeY) ||
        !isfinite(wrapperMaxX) || !isfinite(wrapperMaxY) ||
        !isfinite(plateMaxX) || !isfinite(plateMaxY)) return 0;
    double x=nativeX+(plateMaxX-wrapperMaxX);
    double y=nativeY+(plateMaxY-wrapperMaxY);
    if (!isfinite(x) || !isfinite(y)) return 0;
    *outX=x;*outY=y;return 1;
}
#endif
