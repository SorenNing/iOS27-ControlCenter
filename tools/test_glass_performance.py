#!/usr/bin/env python3
"""Byte-exact production raster regression, operation counts and fault injection.

The frozen oracle is the unmodified 49e02e6 production raster slice. Compile
only a portable C test harness, never the tweak. No timing/performance claims
are inferred from this Linux harness. Override CC to exercise another compiler.
"""
from pathlib import Path
import hashlib
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
# Frozen production code, not a second mathematical/image implementation.
REFERENCE = r'''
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
    for (size_t y = 0; y < s.edgeHeight; ++y) {
        if (C18Cancelled(request)) { free(shade); free(glow); return NO; }
        for (size_t x = 0; x < s.edgeWidth; ++x) {
            const C18GlassSDF g = C18GlassRoundedRectSDF(x + 0.5 - cx,
                                       y + 0.5 - cy, halfW, halfH, r);
            const double d = g.distance, nx = g.normalX, ny = g.normalY;
            if (d > 4 || d < -150) continue;
            const double nx2 = nx * nx, ny2 = ny * ny;
            const double side = nx2 * nx2 * nx2;
            const double inside = C18GlassRimCoverage(d, nx, ny);
            const double near = C18GlassRimCoverage(d - 1.4, nx, ny);
            const double far = C18GlassRimCoverage(d - 2.8, nx, ny);
            double a = (near - inside) * (s.dark ? 0.70 * side : 0.12 + 0.23 * side)
                     + (far - near) * (s.dark ? 0.34 * side : 0.06 + 0.11 * side);
            double level = 0;
            if (inside > 0) {
                const double depth = fmax(-d, 0);
                level = C18GlowProfile(depth / 1.35, s.dark) * (1.30 * 1.40 * 1.50) * pow(ny2, 0.8) * inside;
                if (ny < 0) {
                    const double t = (depth - 33) / 23.5;
                    a += 0.016 * exp(-t * t) * ny2 * inside;
                }
                const double t = depth / 45.5;
                a += 0.021 * exp(-t * t) * nx2 * inside;
            }
            const size_t i = (y * s.edgeWidth + x) * 4;
            shade[i + 3] = (uint8_t)(C18GlassClamp(a * 1.50, 0, 1) * 255);
            const uint8_t b = (uint8_t)C18GlassClamp(level, 0, 255);
            glow[i] = glow[i + 1] = glow[i + 2] = glow[i + 3] = b;
        }
    }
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
    const size_t rows = (size_t)ceil(shapeH);
    const size_t width = s.shadowWidth, height = s.shadowHeight;
    float *horizontal = calloc(rows * width, sizeof(float));
    uint8_t *bytes = calloc(width * height, 4);
    if (!horizontal || !bytes) { free(horizontal); free(bytes); return NO; }
    for (size_t row = 0; row < rows; ++row) {
        if (C18Cancelled(request)) { free(horizontal); free(bytes); return NO; }
        const double py = row + 0.5;
        if (py >= shapeH) continue;
        const double dy = fmax(fabs(py - shapeH / 2) - (shapeH / 2 - r), 0);
        const double half = sqrt(fmax(r * r - dy * dy, 0));
        const double start = left + r - half;
        const double end = left + s.width * scale - r + half;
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
    for (size_t y = 0; y < height; ++y) {
        if (C18Cancelled(request)) { free(horizontal); free(bytes); return NO; }
        const int middle = (int)y - topInteger;
        for (size_t x = 0; x < width; ++x) {
            double coverage = 0;
            for (int k = -reach; k <= reach; ++k) {
                const int row = middle - k;
                if (row >= 0 && row < (int)rows)
                    coverage += horizontal[(size_t)row * width + x] * weights[k + reach];
            }
            bytes[(y * width + x) * 4 + 3] = (uint8_t)
                       (C18GlassClamp(coverage * (0.012 * 1.50), 0, 1) * 255 + 0.5);
        }
    }
    free(horizontal);
    raster->shadow = C18CreateRGBA(bytes, width, height);
    return raster->shadow != NULL;
}

'''
REFERENCE_SHA256 = '741e0d24986af499aae38e0cfb00de6f588a4ba26cee74a388bc112bb5d07f12'

HEADER = r'''
#include "C18GlassMath.h"
#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
typedef int BOOL;
#define YES 1
#define NO 0
static const double C18BodyInset=2.0/3.0,C18EdgeMargin=2,C18ShadowMargin=17;
typedef struct { double width,height,radius,scale,shadowScale; size_t edgeWidth,edgeHeight,shadowWidth,shadowHeight; BOOL dark,continuous; } C18GlassSpec;
typedef struct { C18GlassSpec spec; } C18GlassRequest;
typedef struct { uint8_t *shade,*glow,*shadow; } C18GlassRaster;
static size_t allocations,failAllocation,liveAllocations,cancelAt,cancelCalls;
static size_t sdfCalls,erfcCalls,expCalls,powCalls,maxScratch;
static void *testCalloc(size_t n,size_t size) {
    if (++allocations==failAllocation) return NULL;
    void *p=calloc(n,size);
    if(p) ++liveAllocations;
    return p;
}
static void testFree(void *p) { if(p) { assert(liveAllocations); --liveAllocations; free(p); } }
static C18GlassSDF countSDF(double x,double y,double w,double h,double r) {
    ++sdfCalls;return C18GlassRoundedRectSDF(x,y,w,h,r);
}
static double countErfc(double x) { ++erfcCalls;return erfc(x); }
static double countExp(double x) { ++expCalls;return exp(x); }
static double countPow(double x,double y) { ++powCalls;return pow(x,y); }
static BOOL C18Cancelled(C18GlassRequest *r) { (void)r;return ++cancelCalls==cancelAt; }
static uint8_t *C18CreateRGBA(uint8_t *b,size_t w,size_t h) { (void)w;(void)h;return b; }
#define calloc testCalloc
#define free testFree
#define C18GlassRoundedRectSDF countSDF
#define erfc countErfc
#define exp countExp
#define pow countPow
'''

TESTS = r'''
static unsigned cases;
static unsigned long long comparedBytes,oldSDF,newSDF,oldErfc,newErfc,oldExp,newExp,oldPow,newPow;
static void reset(void) {
    assert(!liveAllocations);
    allocations=failAllocation=cancelAt=cancelCalls=0;
    sdfCalls=erfcCalls=expCalls=powCalls=0;
}
static C18GlassSpec makeSpec(double w,double h,double radius,double scale,int dark) {
    C18GlassSpec s={0};
    s.width=w;s.height=h;s.radius=fmin(fmax(radius,0),fmin(w,h)/2);s.dark=dark;
    s.scale=C18GlassRasterScale(w,h,2,scale,2048,1024*1024);
    s.shadowScale=C18GlassRasterScale(w,h,17,2,2048,1024*1024);
    s.edgeWidth=ceil((w+4)*s.scale);s.edgeHeight=ceil((h+4)*s.scale);
    s.shadowWidth=ceil((w+34)*s.shadowScale);s.shadowHeight=ceil((h+34)*s.shadowScale);
    assert(s.edgeWidth<=2048&&s.edgeHeight<=2048);
    assert(s.shadowWidth<=2048&&s.shadowHeight<=2048);
    return s;
}
static void release(C18GlassRaster r) { free(r.shade);free(r.glow);free(r.shadow); }
static void equalBuffer(const uint8_t *a,const uint8_t *b,size_t size,const char *kind,C18GlassSpec s) {
    if(memcmp(a,b,size)) {
        for(size_t i=0;i<size;++i) if(a[i]!=b[i]) {
            fprintf(stderr,"%s byte %zu: %u != %u geometry %.17g/%.17g/r%.17g/sc%.17g/ss%.17g/d%d\n",
                    kind,i,a[i],b[i],s.width,s.height,s.radius,s.scale,s.shadowScale,s.dark);
            abort();
        }
    }
    comparedBytes+=size;
}
static void compare(C18GlassSpec s,int failScratch) {
    C18GlassRequest q={s};C18GlassRaster a={0},b={0};reset();
    assert(RefC18RenderEdges(&q,&a));assert(RefC18RenderShadow(&q,&a));
    oldSDF+=sdfCalls;oldErfc+=erfcCalls;oldExp+=expCalls;oldPow+=powCalls;
    sdfCalls=erfcCalls=expCalls=powCalls=0;allocations=0;
    failAllocation=failScratch?3:0;
    assert(C18RenderEdges(&q,&b));assert(C18RenderShadow(&q,&b));
    if(!failScratch) {
        newSDF+=sdfCalls;newErfc+=erfcCalls;newExp+=expCalls;newPow+=powCalls;
    } else {
        // The optional allocation really failed: original edge path ran.
        assert(sdfCalls==s.edgeWidth*s.edgeHeight);
    }
    equalBuffer(a.shade,b.shade,s.edgeWidth*s.edgeHeight*4,"shade",s);
    equalBuffer(a.glow,b.glow,s.edgeWidth*s.edgeHeight*4,"glow",s);
    equalBuffer(a.shadow,b.shadow,s.shadowWidth*s.shadowHeight*4,"shadow",s);
    release(a);release(b);assert(!liveAllocations);++cases;
    size_t scratch=s.edgeWidth*sizeof(C18EdgeColumn);
    assert(scratch<=64*1024);if(scratch>maxScratch)maxScratch=scratch;
}
static void allocationFailures(C18GlassSpec s) {
    for(size_t n=1;n<=5;++n) {
        reset();failAllocation=n;C18GlassRequest q={s};C18GlassRaster r={0};
        BOOL ok=C18RenderEdges(&q,&r);
        if(ok)ok=C18RenderShadow(&q,&r);
        assert(ok==(n==3));release(r);assert(!liveAllocations);
    }
}
static void cancellations(C18GlassSpec s) {
    size_t rows=(size_t)ceil(s.height*s.shadowScale);
    size_t checks[]={1,s.edgeHeight,s.edgeHeight+1,s.edgeHeight+rows,
                     s.edgeHeight+rows+1,s.edgeHeight+rows+s.shadowHeight};
    for(size_t i=0;i<sizeof(checks)/sizeof(checks[0]);++i) {
        reset();cancelAt=checks[i];C18GlassRequest q={s};C18GlassRaster r={0};
        BOOL ok=C18RenderEdges(&q,&r);
        if(ok)ok=C18RenderShadow(&q,&r);
        assert(!ok);release(r);assert(!liveAllocations);
    }
}
static uint32_t rng=0x18c018;
static double randomUnit(void) { rng=rng*1664525u+1013904223u;return (rng>>8)/16777216.0; }
int main(void) {
    // Non-square/capsule/circle/zero-radius; fractional centers; scale limiting;
    // radius clamp, near-body-minimum sizes and non-2x shadow sampling.
    const double geometries[][3]={
        {360,180,26},{80,180,40},{120,120,12},{74.125,37.375,18.6875},
        {3.5,4.75,0.5},{200.1,9.9,4.95}
    };
    // Typical editor dimensions get one representative 2x pass per mode;
    // fractional/capsule/narrow cases span two scales and both appearances.
    for(size_t i=0;i<sizeof(geometries)/sizeof(geometries[0]);++i)
      for(int dark=0;dark<2;++dark)for(int sc=2;sc<=3;++sc) {
        C18GlassSpec s=makeSpec(geometries[i][0],geometries[i][1],geometries[i][2],sc,dark);
        compare(s,0);
        C18GlassSpec compact=makeSpec(C18GlassCompactExtent(s.width,s.radius,s.scale,s.shadowScale),
             C18GlassCompactExtent(s.height,s.radius,s.scale,s.shadowScale),s.radius,sc,dark);
        // Production compact path retains target sampling scales.
        compact.scale=s.scale;compact.shadowScale=s.shadowScale;
        compact.edgeWidth=ceil((compact.width+4)*compact.scale);
        compact.edgeHeight=ceil((compact.height+4)*compact.scale);
        compact.shadowWidth=ceil((compact.width+34)*compact.shadowScale);
        compact.shadowHeight=ceil((compact.height+34)*compact.shadowScale);
        compare(compact,0);
      }
    for(int i=0;i<8;++i) {
        double w=1.34+randomUnit()*140,h=1.34+randomUnit()*180;
        compare(makeSpec(w,h,randomUnit()*fmin(w,h),1+3*randomUnit(),i%2),0);
    }
    compare(makeSpec(91.25,147.75,27.125,3,0),1);
    compare(makeSpec(91.25,147.75,27.125,3,1),1);
    allocationFailures(makeSpec(32.25,65.75,12.125,3,0));
    cancellations(makeSpec(32.25,65.75,12.125,3,0));
    assert(newSDF<oldSDF&&newErfc<oldErfc&&newExp<oldExp&&newPow<oldPow);
    printf("BYTE_EXACT_PRODUCTION_OK cases=%u RGBA_bytes=%llu scratch_max=%zu scratch_cap=65536\n",
           cases,comparedBytes,maxScratch);
    printf("MATH_CALLS baseline->optimized SDF=%llu->%llu erfc=%llu->%llu exp=%llu->%llu pow=%llu->%llu\n",
           oldSDF,newSDF,oldErfc,newErfc,oldExp,newExp,oldPow,newPow);
    puts("FAULT_INJECTION_OK optional-table fallback=2 modes; required-allocation failures=4; cancellation checkpoints=6; live_allocations=0");
    return 0;
}
'''


def main():
    reference = REFERENCE.lstrip('\n')
    assert hashlib.sha256(reference.encode()).hexdigest() == REFERENCE_SHA256
    source = (ROOT / 'C18GlassView.m').read_text()
    production = source[source.index('static double C18GlowProfile'):
                        source.index('static dispatch_queue_t C18RasterQueue')]
    # Compile both exact production slices against the same unchanged SDF/math.
    for name in ('C18GlowProfile', 'C18RenderEdges', 'C18RenderShadow'):
        reference = reference.replace(name, 'Ref' + name)
    code = HEADER + reference + production.replace('request.spec', 'request->spec') + TESTS
    code = code.replace('request.spec', 'request->spec')
    with tempfile.TemporaryDirectory(prefix='cc18-raster-performance-') as directory:
        path = Path(directory)
        (path / 'test.c').write_text(code)
        subprocess.run([os.environ.get('CC', 'cc'), '-O2', '-std=c99', '-Wall', '-Wextra',
                        '-Werror', '-I', str(ROOT), str(path / 'test.c'), '-lm',
                        '-o', str(path / 'test')], check=True)
        subprocess.run([str(path / 'test')], check=True)
    print('FROZEN_BASELINE_SHA256=' + REFERENCE_SHA256, flush=True)


if __name__ == '__main__':
    main()
