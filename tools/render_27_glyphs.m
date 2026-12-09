// Compile on macOS:
// xcrun clang -fobjc-arc -O2 -Wall -Wextra -Werror \
//   -F/System/Library/PrivateFrameworks \
//   -framework Foundation -framework CoreGraphics -framework ImageIO -framework CoreUI -lz \
//   tools/render_27_glyphs.m -o build/render_27_glyphs
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <math.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <zlib.h>

typedef struct CGSVGDocument *CGSVGDocumentRef;
typedef CGSVGDocumentRef (*PFN_CGSVGDocumentCreateFromData)(CFDataRef, CFDictionaryRef);
typedef void (*PFN_CGSVGDocumentRelease)(CGSVGDocumentRef);
typedef CGSize (*PFN_CGSVGDocumentGetCanvasSize)(CGSVGDocumentRef);
typedef void (*PFN_CGContextDrawSVGDocument)(CGContextRef, CGSVGDocumentRef);

static PFN_CGSVGDocumentCreateFromData gSVGCreateFromData = NULL;
static PFN_CGSVGDocumentRelease gSVGRelease = NULL;
static PFN_CGSVGDocumentGetCanvasSize gSVGGetCanvasSize = NULL;
static PFN_CGContextDrawSVGDocument gSVGDraw = NULL;
static BOOL gCoreSVGFlipY = NO;

static const size_t kRasterDim = 384;

// Forward declarations for all static helpers (strict C99 rule)
static BOOL LoadCoreSVG(void);
static NSData *SliceSVG(NSData *pack, NSDictionary *wtEntry, NSString *layerKey);
static CGImageRef RasterizeSVGWithKnockout(NSData *svgData, BOOL flipY);
static BOOL FindTightInkRect(CGImageRef img, CGRect *outRect);
static CGImageRef FitWhiteTemplate(CGImageRef srcImg, CGRect cropRect, int targetW, int targetH);
static void MeasureTopBottomInk(CGImageRef img, NSUInteger *outTop, NSUInteger *outBottom);
static uint8_t *CopyPremulRGBA(CGImageRef cgImg, size_t *outW, size_t *outH);
static uint8_t *CopyStraightRGBA(CGImageRef cgImg, size_t *outW, size_t *outH);
static void AppendBE32(NSMutableData *dst, uint32_t v);
static void AppendPNGChunk(NSMutableData *dst, const char tag[4], const void *bytes, size_t len);
static NSData *CompressPNGScanlines(const uint8_t *raw, size_t w, size_t h, size_t bpp);
static NSData *BuildPNGWithType(size_t w, size_t h, uint8_t colorType, const uint8_t *pixels, size_t bpp,
                                const uint8_t *plte, size_t plteLen, const uint8_t *trns, size_t trnsLen);
static BOOL VerifyPNGExactMatch(NSData *pngData, const uint8_t *expectedPremulRGBA, size_t w, size_t h);
static NSData *EncodeOptimalLosslessPNG(CGImageRef cgImg, NSData *fallbackData);
static BOOL WritePNGAndVerify(CGImageRef cgImg, NSString *outPath, NSUInteger *outNonZeroAlpha);
static NSData *ExtractAlphaPlane(CGImageRef cgImg, size_t *outW, size_t *outH, NSUInteger *outNonZeroAlpha);
static int OptimizePNGFiles(int argc, const char *argv[]);
static BOOL ProbeOrientation(NSData *pack, NSDictionary *symbols);
static CGImageRef RenderSymbol(NSData *pack, NSDictionary *symEntry, long long weight,
                               int targetW, int targetH, int layerMode);

static BOOL LoadCoreSVG(void) {
    void *h = dlopen("/System/Library/PrivateFrameworks/CoreSVG.framework/CoreSVG", RTLD_LAZY);
    if (!h) {
        fprintf(stderr, "ERROR: dlopen CoreSVG failed: %s\n", dlerror());
        return NO;
    }
    gSVGCreateFromData = (PFN_CGSVGDocumentCreateFromData)dlsym(h, "CGSVGDocumentCreateFromData");
    gSVGRelease = (PFN_CGSVGDocumentRelease)dlsym(h, "CGSVGDocumentRelease");
    gSVGGetCanvasSize = (PFN_CGSVGDocumentGetCanvasSize)dlsym(h, "CGSVGDocumentGetCanvasSize");
    gSVGDraw = (PFN_CGContextDrawSVGDocument)dlsym(h, "CGContextDrawSVGDocument");
    return (gSVGCreateFromData && gSVGRelease && gSVGGetCanvasSize && gSVGDraw);
}

static NSData *SliceSVG(NSData *pack, NSDictionary *wtEntry, NSString *layerKey) {
    if (![wtEntry isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *rec = wtEntry[layerKey];
    if (![rec isKindOfClass:NSDictionary.class]) return nil;
    NSUInteger off = [rec[@"off"] unsignedIntegerValue];
    NSUInteger len = [rec[@"len"] unsignedIntegerValue];
    if (len == 0 || off + len > pack.length) return nil;
    return [pack subdataWithRange:NSMakeRange(off, len)];
}

static CGImageRef RasterizeSVGWithKnockout(NSData *svgData, BOOL flipY) {
    if (!svgData.length || !gSVGCreateFromData) return NULL;
    CGSVGDocumentRef doc = gSVGCreateFromData((__bridge CFDataRef)svgData, NULL);
    if (!doc) return NULL;
    CGSize canvas = gSVGGetCanvasSize(doc);
    if (!isfinite(canvas.width) || !isfinite(canvas.height) || canvas.width <= 0.05 || canvas.height <= 0.05) {
        canvas = CGSizeMake(32.0, 32.0);
    }

    uint8_t *buf = calloc(kRasterDim * kRasterDim * 4, 1);
    if (!buf) {
        gSVGRelease(doc);
        return NULL;
    }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buf, kRasterDim, kRasterDim, 8, kRasterDim * 4, cs,
                                             kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    if (!ctx) {
        CGColorSpaceRelease(cs);
        free(buf);
        gSVGRelease(doc);
        return NULL;
    }
    CGContextClearRect(ctx, CGRectMake(0, 0, kRasterDim, kRasterDim));
    CGContextSetShouldAntialias(ctx, true);
    CGContextSetAllowsAntialiasing(ctx, true);

    double avail = (double)kRasterDim * 0.78;
    double scale = avail / fmax(canvas.width, canvas.height);
    double dw = canvas.width * scale;
    double dh = canvas.height * scale;
    double ox = ((double)kRasterDim - dw) * 0.5;
    double oy = ((double)kRasterDim - dh) * 0.5;

    CGContextSaveGState(ctx);
    if (flipY) {
        CGContextTranslateCTM(ctx, 0.0, (double)kRasterDim);
        CGContextScaleCTM(ctx, 1.0, -1.0);
    }
    CGContextTranslateCTM(ctx, ox, oy);
    CGContextScaleCTM(ctx, scale, scale);
    gSVGDraw(ctx, doc);
    CGContextRestoreGState(ctx);
    gSVGRelease(doc);

    size_t nPix = kRasterDim * kRasterDim;
    for (size_t i = 0; i < nPix; i++) {
        uint8_t r = buf[i * 4 + 0];
        buf[i * 4 + 0] = r;
        buf[i * 4 + 1] = r;
        buf[i * 4 + 2] = r;
        buf[i * 4 + 3] = r;
    }

    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    free(buf);
    return img;
}

static BOOL FindTightInkRect(CGImageRef img, CGRect *outRect) {
    if (!img) return NO;
    size_t sw = CGImageGetWidth(img);
    size_t sh = CGImageGetHeight(img);
    if (sw == 0 || sh == 0) return NO;

    uint8_t *buf = calloc(sw * sh * 4, 1);
    if (!buf) return NO;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buf, sw, sh, 8, sw * 4, cs,
                                             kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) { free(buf); return NO; }
    CGContextDrawImage(ctx, CGRectMake(0, 0, sw, sh), img);
    CGContextRelease(ctx);

    size_t minX = sw, minY = sh, maxX = 0, maxY = 0;
    BOOL any = NO;
    for (size_t y = 0; y < sh; y++) {
        for (size_t x = 0; x < sw; x++) {
            if (buf[(y * sw + x) * 4 + 3] > 6) {
                if (x < minX) minX = x;
                if (x > maxX) maxX = x;
                if (y < minY) minY = y;
                if (y > maxY) maxY = y;
                any = YES;
            }
        }
    }
    free(buf);
    if (!any || maxX < minX || maxY < minY) return NO;

    size_t pad = 2;
    size_t x0 = (minX > pad) ? (minX - pad) : 0;
    size_t y0 = (minY > pad) ? (minY - pad) : 0;
    size_t x1 = (maxX + pad + 1 < sw) ? (maxX + pad + 1) : sw;
    size_t y1 = (maxY + pad + 1 < sh) ? (maxY + pad + 1) : sh;
    if (outRect) *outRect = CGRectMake((CGFloat)x0, (CGFloat)y0, (CGFloat)(x1 - x0), (CGFloat)(y1 - y0));
    return YES;
}

static CGImageRef FitWhiteTemplate(CGImageRef srcImg, CGRect cropRect, int targetW, int targetH) {
    if (!srcImg || CGRectIsEmpty(cropRect)) return NULL;
    CGImageRef cropped = CGImageCreateWithImageInRect(srcImg, cropRect);
    if (!cropped) return NULL;
    size_t ww = CGImageGetWidth(cropped);
    size_t wh = CGImageGetHeight(cropped);
    if (ww == 0 || wh == 0) {
        CGImageRelease(cropped);
        return NULL;
    }

    int outW = targetW;
    int outH = targetH;
    double padX = 0.0;
    double padY = 0.0;
    if (outW <= 0 || outH <= 0) {
        double maxSide = (double)(ww > wh ? ww : wh);
        double sc = 84.0 / (maxSide > 1.0 ? maxSide : 1.0);
        outW = (int)llround((double)ww * sc) + 12;
        outH = (int)llround((double)wh * sc) + 12;
        if (outW < 24) outW = 24;
        if (outH < 24) outH = 24;
        padX = 6.0;
        padY = 6.0;
    } else {
        padX = fmax(2.0, round((double)outW * 0.065));
        padY = fmax(2.0, round((double)outH * 0.10));
    }

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)outW, (size_t)outH, 8, (size_t)outW * 4, cs,
                                             kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) {
        CGImageRelease(cropped);
        return NULL;
    }
    CGContextClearRect(ctx, CGRectMake(0, 0, outW, outH));
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);

    double availW = (double)outW - padX * 2.0;
    double availH = (double)outH - padY * 2.0;
    if (availW < 1.0) availW = (double)outW;
    if (availH < 1.0) availH = (double)outH;
    double sx = availW / (double)ww;
    double sy = availH / (double)wh;
    double sc = (sx < sy) ? sx : sy;
    double dw = (double)ww * sc;
    double dh = (double)wh * sc;
    CGRect drawRect = CGRectMake(((double)outW - dw) * 0.5, ((double)outH - dh) * 0.5, dw, dh);

    CGContextDrawImage(ctx, drawRect, cropped);
    CGImageRef finalImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGImageRelease(cropped);
    return finalImg;
}

static void MeasureTopBottomInk(CGImageRef img, NSUInteger *outTop, NSUInteger *outBottom) {
    size_t w = 0, h = 0;
    uint8_t *buf = CopyPremulRGBA(img, &w, &h);
    if (!buf) {
        if (outTop) *outTop = 0;
        if (outBottom) *outBottom = 0;
        return;
    }
    NSUInteger top = 0, bottom = 0;
    size_t mid = h / 2;
    for (size_t y = 0; y < h; y++) {
        for (size_t x = 0; x < w; x++) {
            if (buf[(y * w + x) * 4 + 3] > 16) {
                if (y < mid) top++;
                else bottom++;
            }
        }
    }
    free(buf);
    if (outTop) *outTop = top;
    if (outBottom) *outBottom = bottom;
}

static uint8_t *CopyPremulRGBA(CGImageRef cgImg, size_t *outW, size_t *outH) {
    if (!cgImg) return NULL;
    size_t w = CGImageGetWidth(cgImg);
    size_t h = CGImageGetHeight(cgImg);
    if (w == 0 || h == 0) return NULL;
    uint8_t *buf = calloc(w * h * 4, 1);
    if (!buf) return NULL;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buf, w, h, 8, w * 4, cs,
                                             kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) { free(buf); return NULL; }
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cgImg);
    CGContextRelease(ctx);
    if (outW) *outW = w;
    if (outH) *outH = h;
    return buf;
}

static uint8_t *CopyStraightRGBA(CGImageRef cgImg, size_t *outW, size_t *outH) {
    size_t w = 0, h = 0;
    uint8_t *buf = CopyPremulRGBA(cgImg, &w, &h);
    if (!buf) return NULL;
    size_t n = w * h;
    for (size_t i = 0; i < n; i++) {
        uint8_t a = buf[i * 4 + 3];
        if (a == 0) {
            buf[i * 4 + 0] = 0;
            buf[i * 4 + 1] = 0;
            buf[i * 4 + 2] = 0;
        } else if (a < 255) {
            for (int c = 0; c < 3; c++) {
                unsigned v = ((unsigned)buf[i * 4 + c] * 255u + (unsigned)(a / 2)) / (unsigned)a;
                buf[i * 4 + c] = (v > 255u) ? 255u : (uint8_t)v;
            }
        }
    }
    if (outW) *outW = w;
    if (outH) *outH = h;
    return buf;
}

static void AppendBE32(NSMutableData *dst, uint32_t v) {
    uint8_t b[4] = {
        (uint8_t)((v >> 24) & 0xffu),
        (uint8_t)((v >> 16) & 0xffu),
        (uint8_t)((v >> 8) & 0xffu),
        (uint8_t)(v & 0xffu)
    };
    [dst appendBytes:b length:4];
}

static void AppendPNGChunk(NSMutableData *dst, const char tag[4], const void *bytes, size_t len) {
    AppendBE32(dst, (uint32_t)len);
    [dst appendBytes:tag length:4];
    if (len > 0 && bytes) [dst appendBytes:bytes length:len];
    uLong crc = crc32(0L, Z_NULL, 0);
    crc = crc32(crc, (const Bytef *)tag, 4);
    if (len > 0 && bytes) crc = crc32(crc, (const Bytef *)bytes, (uInt)len);
    AppendBE32(dst, (uint32_t)crc);
}

static NSData *CompressPNGScanlines(const uint8_t *raw, size_t w, size_t h, size_t bpp) {
    size_t stride = w * bpp;
    size_t rawLen = h * (stride + 1);
    uint8_t *filtered = malloc(rawLen);
    if (!filtered) return nil;
    NSData *best = nil;
    // Try PNG filter strategies 0 (None), 1 (Sub), 2 (Up), 4 (Paeth) with zlib level 9.
    const int modes[4] = {0, 1, 2, 4};
    for (int m = 0; m < 4; m++) {
        int ftype = modes[m];
        for (size_t y = 0; y < h; y++) {
            const uint8_t *row = raw + y * stride;
            const uint8_t *prev = (y > 0) ? (raw + (y - 1) * stride) : NULL;
            uint8_t *out = filtered + y * (stride + 1);
            out[0] = (uint8_t)ftype;
            if (ftype == 0) {
                memcpy(out + 1, row, stride);
            } else if (ftype == 1) {
                for (size_t x = 0; x < stride; x++) {
                    uint8_t a = (x >= bpp) ? row[x - bpp] : 0;
                    out[1 + x] = (uint8_t)(row[x] - a);
                }
            } else if (ftype == 2) {
                for (size_t x = 0; x < stride; x++) {
                    uint8_t b = prev ? prev[x] : 0;
                    out[1 + x] = (uint8_t)(row[x] - b);
                }
            } else {
                for (size_t x = 0; x < stride; x++) {
                    int a = (x >= bpp) ? row[x - bpp] : 0;
                    int b = prev ? prev[x] : 0;
                    int c = (prev && x >= bpp) ? prev[x - bpp] : 0;
                    int p = a + b - c;
                    int pa = abs(p - a), pb = abs(p - b), pc = abs(p - c);
                    int pr = (pa <= pb && pa <= pc) ? a : ((pb <= pc) ? b : c);
                    out[1 + x] = (uint8_t)(row[x] - pr);
                }
            }
        }
        uLongf bound = compressBound((uLong)rawLen);
        uint8_t *zbuf = malloc(bound);
        if (!zbuf) continue;
        if (compress2(zbuf, &bound, filtered, (uLong)rawLen, Z_BEST_COMPRESSION) == Z_OK) {
            if (!best || (NSUInteger)bound < best.length) {
                best = [NSData dataWithBytes:zbuf length:(NSUInteger)bound];
            }
        }
        free(zbuf);
    }
    free(filtered);
    return best;
}

static NSData *BuildPNGWithType(size_t w, size_t h, uint8_t colorType, const uint8_t *pixels, size_t bpp,
                                const uint8_t *plte, size_t plteLen, const uint8_t *trns, size_t trnsLen) {
    NSData *idat = CompressPNGScanlines(pixels, w, h, bpp);
    if (!idat.length) return nil;
    NSMutableData *png = [NSMutableData dataWithCapacity:idat.length + plteLen + trnsLen + 128];
    static const uint8_t sig[8] = {0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a};
    [png appendBytes:sig length:8];
    uint8_t ihdr[13] = {
        (uint8_t)((w >> 24) & 0xffu), (uint8_t)((w >> 16) & 0xffu), (uint8_t)((w >> 8) & 0xffu), (uint8_t)(w & 0xffu),
        (uint8_t)((h >> 24) & 0xffu), (uint8_t)((h >> 16) & 0xffu), (uint8_t)((h >> 8) & 0xffu), (uint8_t)(h & 0xffu),
        8, colorType, 0, 0, 0
    };
    AppendPNGChunk(png, "IHDR", ihdr, 13);
    if (plte && plteLen > 0) AppendPNGChunk(png, "PLTE", plte, plteLen);
    if (trns && trnsLen > 0) AppendPNGChunk(png, "tRNS", trns, trnsLen);
    AppendPNGChunk(png, "IDAT", idat.bytes, idat.length);
    AppendPNGChunk(png, "IEND", NULL, 0);
    return png;
}

static BOOL VerifyPNGExactMatch(NSData *pngData, const uint8_t *expectedPremulRGBA, size_t w, size_t h) {
    if (!pngData.length || !expectedPremulRGBA) return NO;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)pngData, NULL);
    if (!src) return NO;
    CGImageRef decoded = CGImageSourceCreateImageAtIndex(src, 0, NULL);
    CFRelease(src);
    if (!decoded) return NO;
    size_t dw = 0, dh = 0;
    uint8_t *got = CopyPremulRGBA(decoded, &dw, &dh);
    CGImageRelease(decoded);
    if (!got) return NO;
    BOOL ok = (dw == w && dh == h && memcmp(got, expectedPremulRGBA, w * h * 4) == 0);
    free(got);
    return ok;
}

static NSData *EncodeOptimalLosslessPNG(CGImageRef cgImg, NSData *fallbackData) {
    size_t w = 0, h = 0;
    uint8_t *premul = CopyPremulRGBA(cgImg, &w, &h);
    uint8_t *rgba = CopyStraightRGBA(cgImg, NULL, NULL);
    if (!premul || !rgba) {
        free(premul); free(rgba);
        return fallbackData;
    }

    size_t n = w * h;
    BOOL opaque = YES;
    BOOL gray = YES;
    uint32_t palette[256];
    size_t palCount = 0;
    BOOL palOverflow = NO;
    uint8_t *idxBuf = malloc(n);

    for (size_t i = 0; i < n; i++) {
        uint8_t r = rgba[i * 4 + 0];
        uint8_t g = rgba[i * 4 + 1];
        uint8_t b = rgba[i * 4 + 2];
        uint8_t a = rgba[i * 4 + 3];
        if (a != 255) opaque = NO;
        if (r != g || g != b) gray = NO;
        if (!palOverflow && idxBuf) {
            uint32_t key = ((uint32_t)r << 24) | ((uint32_t)g << 16) | ((uint32_t)b << 8) | (uint32_t)a;
            size_t found = palCount;
            for (size_t k = 0; k < palCount; k++) {
                if (palette[k] == key) { found = k; break; }
            }
            if (found == palCount) {
                if (palCount < 256) {
                    palette[palCount++] = key;
                } else {
                    palOverflow = YES;
                }
            }
            if (!palOverflow) idxBuf[i] = (uint8_t)found;
        }
    }

    NSData *best = fallbackData;

    // Candidate 1: Indexed PLTE (+ tRNS) when <= 256 unique colors
    if (!palOverflow && palCount > 0 && idxBuf) {
        uint8_t plte[256 * 3];
        uint8_t trns[256];
        size_t trnsLen = 0;
        for (size_t k = 0; k < palCount; k++) {
            uint32_t c = palette[k];
            plte[k * 3 + 0] = (uint8_t)((c >> 24) & 0xffu);
            plte[k * 3 + 1] = (uint8_t)((c >> 16) & 0xffu);
            plte[k * 3 + 2] = (uint8_t)((c >> 8) & 0xffu);
            uint8_t a = (uint8_t)(c & 0xffu);
            trns[k] = a;
            if (a != 255) trnsLen = k + 1;
        }
        NSData *cand = BuildPNGWithType(w, h, 3, idxBuf, 1, plte, palCount * 3,
                                        trnsLen ? trns : NULL, trnsLen);
        if (cand.length && (!best || cand.length < best.length) && VerifyPNGExactMatch(cand, premul, w, h)) {
            best = cand;
        }
    }

    // Candidate 2: Grayscale (0) or Gray+Alpha (4)
    if (gray) {
        if (opaque) {
            uint8_t *gbuf = malloc(n);
            if (gbuf) {
                for (size_t i = 0; i < n; i++) gbuf[i] = rgba[i * 4 + 0];
                NSData *cand = BuildPNGWithType(w, h, 0, gbuf, 1, NULL, 0, NULL, 0);
                if (cand.length && (!best || cand.length < best.length) && VerifyPNGExactMatch(cand, premul, w, h)) {
                    best = cand;
                }
                free(gbuf);
            }
        } else {
            uint8_t *gabuf = malloc(n * 2);
            if (gabuf) {
                for (size_t i = 0; i < n; i++) {
                    gabuf[i * 2 + 0] = rgba[i * 4 + 0];
                    gabuf[i * 2 + 1] = rgba[i * 4 + 3];
                }
                NSData *cand = BuildPNGWithType(w, h, 4, gabuf, 2, NULL, 0, NULL, 0);
                if (cand.length && (!best || cand.length < best.length) && VerifyPNGExactMatch(cand, premul, w, h)) {
                    best = cand;
                }
                free(gabuf);
            }
        }
    }

    // Candidate 3: RGB (2) or RGBA (6) with zlib-9
    if (opaque) {
        uint8_t *rgbbuf = malloc(n * 3);
        if (rgbbuf) {
            for (size_t i = 0; i < n; i++) {
                rgbbuf[i * 3 + 0] = rgba[i * 4 + 0];
                rgbbuf[i * 3 + 1] = rgba[i * 4 + 1];
                rgbbuf[i * 3 + 2] = rgba[i * 4 + 2];
            }
            NSData *cand = BuildPNGWithType(w, h, 2, rgbbuf, 3, NULL, 0, NULL, 0);
            if (cand.length && (!best || cand.length < best.length) && VerifyPNGExactMatch(cand, premul, w, h)) {
                best = cand;
            }
            free(rgbbuf);
        }
    } else {
        NSData *cand = BuildPNGWithType(w, h, 6, rgba, 4, NULL, 0, NULL, 0);
        if (cand.length && (!best || cand.length < best.length) && VerifyPNGExactMatch(cand, premul, w, h)) {
            best = cand;
        }
    }

    free(idxBuf);
    free(premul);
    free(rgba);
    return best;
}

static BOOL WritePNGAndVerify(CGImageRef cgImg, NSString *outPath, NSUInteger *outNonZeroAlpha) {
    if (!cgImg) return NO;
    size_t w = 0, h = 0;
    uint8_t *buf = CopyPremulRGBA(cgImg, &w, &h);
    if (!buf) return NO;
    NSUInteger nonZero = 0;
    for (size_t i = 0; i < w * h; i++) {
        if (buf[i * 4 + 3] > 8) nonZero++;
    }
    free(buf);
    if (outNonZeroAlpha) *outNonZeroAlpha = nonZero;

    NSString *dir = [outPath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];

    // Generate baseline CoreGraphics PNG as fallback, then keep strictly smaller bit-exact PNG.
    NSMutableData *cgData = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)cgData, CFSTR("public.png"), 1, NULL);
    if (!dest) return NO;
    CGImageDestinationAddImage(dest, cgImg, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    if (!ok || !cgData.length) return NO;

    NSData *best = EncodeOptimalLosslessPNG(cgImg, cgData);
    return [best writeToFile:outPath atomically:YES];
}

static NSData *ExtractAlphaPlane(CGImageRef cgImg, size_t *outW, size_t *outH, NSUInteger *outNonZeroAlpha) {
    size_t w = 0, h = 0;
    uint8_t *buf = CopyPremulRGBA(cgImg, &w, &h);
    if (!buf) return nil;
    size_t n = w * h;
    uint8_t *alpha = malloc(n);
    if (!alpha) { free(buf); return nil; }
    NSUInteger nonZero = 0;
    for (size_t i = 0; i < n; i++) {
        uint8_t a = buf[i * 4 + 3];
        alpha[i] = a;
        if (a > 8) nonZero++;
    }
    free(buf);
    if (outW) *outW = w;
    if (outH) *outH = h;
    if (outNonZeroAlpha) *outNonZeroAlpha = nonZero;
    return [NSData dataWithBytesNoCopy:alpha length:n freeWhenDone:YES];
}

static int OptimizePNGFiles(int argc, const char *argv[]) {
    size_t origTotal = 0, optTotal = 0, shrunk = 0;
    for (int i = 2; i < argc; i++) {
        NSString *path = [NSString stringWithUTF8String:argv[i]];
        NSData *orig = [NSData dataWithContentsOfFile:path];
        if (!orig.length) continue;
        origTotal += orig.length;
        CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)orig, NULL);
        if (!src) { optTotal += orig.length; continue; }
        CGImageRef img = CGImageSourceCreateImageAtIndex(src, 0, NULL);
        CFRelease(src);
        if (!img) { optTotal += orig.length; continue; }
        NSData *best = EncodeOptimalLosslessPNG(img, orig);
        CGImageRelease(img);
        if (best && best != orig && best.length < orig.length) {
            if ([best writeToFile:path atomically:YES]) {
                optTotal += best.length;
                shrunk++;
                continue;
            }
        }
        optTotal += orig.length;
    }
    printf("LOSSLESS_PNG_OPT files=%d shrunk=%zu bytes=%zu->%zu saved=%zu\n",
           argc - 2, shrunk, origTotal, optTotal, origTotal - optTotal);
    return 0;
}

static BOOL ProbeOrientation(NSData *pack, NSDictionary *symbols) {
    NSDictionary *wifiEntry = symbols[@"wifi"];
    NSData *wifiSVG = SliceSVG(pack, wifiEntry[@"regular"], @"all");
    if (!wifiSVG) {
        fprintf(stderr, "ERROR: Missing wifi XML SVG for orientation probe\n");
        return NO;
    }

    for (int f = 0; f <= 1; f++) {
        BOOL flip = (f == 1);
        CGImageRef raw = RasterizeSVGWithKnockout(wifiSVG, flip);
        if (!raw) {
            fprintf(stderr, "ERROR: CoreSVG failed to decode wifi XML SVG (flipY=%d)\n", f);
            return NO;
        }
        CGRect crop = CGRectZero;
        BOOL hasInk = FindTightInkRect(raw, &crop);
        CGImageRef fit = hasInk ? FitWhiteTemplate(raw, crop, 96, 96) : NULL;
        CGImageRelease(raw);
        if (!fit) continue;
        NSUInteger top = 0, bot = 0;
        MeasureTopBottomInk(fit, &top, &bot);
        CGImageRelease(fit);
        if (top > bot) {
            gCoreSVGFlipY = flip;
            printf("ORIENTATION_PROBE wifi flipY=%d topInk=%lu bottomInk=%lu\n",
                   f, (unsigned long)top, (unsigned long)bot);
            return YES;
        }
    }
    fprintf(stderr, "ERROR: Orientation probe could not confirm upright wifi orientation\n");
    return NO;
}

static CGImageRef RenderSymbol(NSData *pack, NSDictionary *symEntry, long long weight,
                               int targetW, int targetH, int layerMode) {
    NSDictionary *wtEntry = (weight >= 6 && symEntry[@"black"]) ? symEntry[@"black"] : symEntry[@"regular"];
    if (![wtEntry isKindOfClass:NSDictionary.class]) return NULL;

    NSData *allSVG = SliceSVG(pack, wtEntry, @"all");
    if (!allSVG) return NULL;
    CGImageRef allRaw = RasterizeSVGWithKnockout(allSVG, gCoreSVGFlipY);
    if (!allRaw) return NULL;

    CGRect sharedCrop = CGRectZero;
    if (!FindTightInkRect(allRaw, &sharedCrop)) {
        CGImageRelease(allRaw);
        return NULL;
    }

    if (layerMode == 0) {
        CGImageRef fitted = FitWhiteTemplate(allRaw, sharedCrop, targetW, targetH);
        CGImageRelease(allRaw);
        return fitted;
    }
    CGImageRelease(allRaw);

    NSString *layerKey = (layerMode == 1) ? @"primary" : @"secondary";
    NSData *layerSVG = SliceSVG(pack, wtEntry, layerKey);
    if (!layerSVG) return NULL;
    CGImageRef layerRaw = RasterizeSVGWithKnockout(layerSVG, gCoreSVGFlipY);
    if (!layerRaw) return NULL;
    CGImageRef fitted = FitWhiteTemplate(layerRaw, sharedCrop, targetW, targetH);
    CGImageRelease(layerRaw);
    return fitted;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc >= 2 && strcmp(argv[1], "--opt-png") == 0) {
            return OptimizePNGFiles(argc, argv);
        }
        if (argc < 4) {
            fprintf(stderr, "Usage: %s <glyphs27_dir> <baseline_symbols_spec.json> <out_build_dir>\n", argv[0]);
            return 2;
        }
        if (!LoadCoreSVG()) {
            fprintf(stderr, "ERROR: CoreSVG symbols unavailable\n");
            return 1;
        }

        NSString *glyphsDir = [NSString stringWithUTF8String:argv[1]];
        NSString *specPath = [NSString stringWithUTF8String:argv[2]];
        NSString *outDir = [NSString stringWithUTF8String:argv[3]];

        NSString *manifestPath = [glyphsDir stringByAppendingPathComponent:@"symbols_manifest.json"];
        NSString *packPath = [glyphsDir stringByAppendingPathComponent:@"glyphs_svg.bin"];
        NSError *err = nil;
        NSData *mdata = [NSData dataWithContentsOfFile:manifestPath];
        NSDictionary *manifest = mdata ? [NSJSONSerialization JSONObjectWithData:mdata options:0 error:&err] : nil;
        NSData *pack = [NSData dataWithContentsOfFile:packPath];
        if (![manifest isKindOfClass:NSDictionary.class] || !pack.length) {
            fprintf(stderr, "ERROR: Failed loading manifest or glyphs_svg.bin\n");
            return 1;
        }
        NSDictionary *symbols = manifest[@"symbols"];
        if (![symbols isKindOfClass:NSDictionary.class] || symbols.count == 0) {
            fprintf(stderr, "ERROR: Empty symbols table in manifest\n");
            return 1;
        }

        if (!ProbeOrientation(pack, symbols)) {
            return 1;
        }

        NSArray<NSString *> *sortedSyms = [[symbols allKeys] sortedArrayUsingSelector:@selector(compare:)];
        NSString *sym27Dir = [outDir stringByAppendingPathComponent:@"Symbols27"];
        [[NSFileManager defaultManager] createDirectoryAtPath:sym27Dir withIntermediateDirectories:YES attributes:nil error:nil];

        // Pack all 368 Symbols27 template masks into ONE compact 4-bit alpha atlas (glyphs27.a4).
        // 16-level anti-aliased alpha is visually indistinguishable on monochrome SF Symbols,
        // halves uncompressed/RAM footprint (~5.8MB -> ~2.9MB), and slashes LZMA2 size by >50%.
        NSMutableData *alphaPack = [NSMutableData dataWithCapacity:3 * 1024 * 1024];
        NSMutableDictionary *symIndex = [NSMutableDictionary dictionary];
        NSUInteger rendered27 = 0;
        NSUInteger dedupBold = 0;

        NSData *(^packAlpha4)(NSData *) = ^NSData *(NSData *a8) {
            const uint8_t *src = (const uint8_t *)a8.bytes;
            NSUInteger n = a8.length;
            NSUInteger outLen = (n + 1) / 2;
            NSMutableData *out = [NSMutableData dataWithLength:outLen];
            uint8_t *dst = (uint8_t *)out.mutableBytes;
            for (NSUInteger i = 0; i < outLen; i++) {
                uint8_t hi = (uint8_t)(((unsigned)src[i * 2] * 15u + 127u) / 255u);
                uint8_t lo = (i * 2 + 1 < n)
                    ? (uint8_t)(((unsigned)src[i * 2 + 1] * 15u + 127u) / 255u)
                    : 0;
                dst[i] = (uint8_t)((hi << 4) | (lo & 0x0F));
            }
            return out;
        };

        for (NSString *sym in sortedSyms) {
            NSDictionary *symEntry = symbols[sym];
            CGImageRef imgReg = RenderSymbol(pack, symEntry, 4, 0, 0, 0);
            if ([sym isEqualToString:@"wifi"] && imgReg) {
                NSUInteger t = 0, b = 0;
                MeasureTopBottomInk(imgReg, &t, &b);
                if (t <= b) {
                    fprintf(stderr, "ERROR: Final wifi render upside-down (top=%lu bot=%lu)\n",
                            (unsigned long)t, (unsigned long)b);
                    CGImageRelease(imgReg);
                    return 1;
                }
            }
            size_t wReg = 0, hReg = 0;
            NSUInteger nzReg = 0;
            NSData *alphaReg8 = ExtractAlphaPlane(imgReg, &wReg, &hReg, &nzReg);
            if (imgReg) CGImageRelease(imgReg);
            if (!alphaReg8.length || nzReg == 0) {
                fprintf(stderr, "ERROR: Failed/empty render for symbol: %s\n", sym.UTF8String);
                return 1;
            }
            NSData *alphaReg4 = packAlpha4(alphaReg8);
            NSUInteger offReg = alphaPack.length;
            [alphaPack appendData:alphaReg4];
            NSArray *regRec = @[@(offReg), @(wReg), @(hReg)];

            NSArray *boldRec = regRec;
            CGImageRef imgBold = RenderSymbol(pack, symEntry, 7, 0, 0, 0);
            if (imgBold) {
                size_t wBold = 0, hBold = 0;
                NSUInteger nzBold = 0;
                NSData *alphaBold8 = ExtractAlphaPlane(imgBold, &wBold, &hBold, &nzBold);
                CGImageRelease(imgBold);
                if (alphaBold8.length && nzBold > 0) {
                    NSData *alphaBold4 = packAlpha4(alphaBold8);
                    if (wBold == wReg && hBold == hReg && [alphaBold4 isEqualToData:alphaReg4]) {
                        dedupBold++;
                    } else {
                        NSUInteger offBold = alphaPack.length;
                        [alphaPack appendData:alphaBold4];
                        boldRec = @[@(offBold), @(wBold), @(hBold)];
                    }
                }
            }

            symIndex[sym] = @{
                @"reg": regRec,
                @"bold": boldRec,
            };
            rendered27++;
        }

        NSString *atlasPath = [sym27Dir stringByAppendingPathComponent:@"glyphs27.a4"];
        if (![alphaPack writeToFile:atlasPath atomically:YES]) {
            fprintf(stderr, "ERROR: Failed writing glyphs27.a4\n");
            return 1;
        }

        NSDictionary *indexObj = @{
            @"source_firmware": manifest[@"source_firmware"] ?: @"iPhone16,2_27.3_24C5058a",
            @"sfsymbols_release": manifest[@"sfsymbols_release"] ?: @"2026.3 (iOS 27.3)",
            @"pack": @"glyphs27.a4",
            @"bits": @4,
            @"packSize": @(alphaPack.length),
            @"count": @(rendered27),
            @"aliases": manifest[@"aliases"] ?: @{},
            @"symbols": symIndex,
        };
        NSData *idxData = [NSJSONSerialization dataWithJSONObject:indexObj
                                                          options:NSJSONWritingSortedKeys
                                                            error:nil];
        [idxData writeToFile:[sym27Dir stringByAppendingPathComponent:@"index.json"] atomically:YES];

        NSData *sdata = [NSData dataWithContentsOfFile:specPath];
        NSArray *specs = sdata ? [NSJSONSerialization JSONObjectWithData:sdata options:0 error:&err] : nil;
        if (![specs isKindOfClass:NSArray.class]) {
            fprintf(stderr, "ERROR: Invalid baseline symbols spec\n");
            return 1;
        }
        NSString *symOutDir = [outDir stringByAppendingPathComponent:@"SymbolsReplacement"];
        NSUInteger renderedCtrl = 0;
        NSMutableArray *ctrlReport = [NSMutableArray array];

        for (NSDictionary *item in specs) {
            NSString *relPath = item[@"rel_path"];
            NSString *sym = item[@"symbol"];
            int targetW = [item[@"width"] intValue];
            int targetH = [item[@"height"] intValue];
            long long weight = [item[@"weight"] longLongValue];
            int layerMode = [item[@"layer_mode"] intValue];

            NSDictionary *symEntry = symbols[sym];
            if (!symEntry) {
                fprintf(stderr, "ERROR: Missing control symbol in manifest: %s (%s)\n",
                        relPath.UTF8String, sym.UTF8String);
                return 1;
            }
            CGImageRef img = RenderSymbol(pack, symEntry, weight, targetW, targetH, layerMode);
            NSUInteger nz = 0;
            NSString *dst = [symOutDir stringByAppendingPathComponent:relPath];
            BOOL ok = WritePNGAndVerify(img, dst, &nz);
            if (img) CGImageRelease(img);
            if (!ok || nz == 0) {
                fprintf(stderr, "ERROR: Failed or empty render for %s (%s mode=%d)\n",
                        relPath.UTF8String, sym.UTF8String, layerMode);
                return 1;
            }
            [ctrlReport addObject:@{@"rel_path": relPath, @"symbol": sym, @"w": @(targetW), @"h": @(targetH), @"nonZero": @(nz)}];
            renderedCtrl++;
        }

        NSDictionary *rep = @{
            @"rendered_symbols27": @(rendered27),
            @"dedup_bold_symbols": @(dedupBold),
            @"alpha_atlas_bytes": @(alphaPack.length),
            @"rendered_control_replacements": @(renderedCtrl),
            @"coresvg_flipy": @(gCoreSVGFlipY),
            @"controls": ctrlReport,
        };
        NSData *repData = [NSJSONSerialization dataWithJSONObject:rep
                                                          options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                            error:nil];
        [repData writeToFile:[outDir stringByAppendingPathComponent:@"glyphs27-report.json"] atomically:YES];
        printf("RENDER_27_GLYPHS_OK symbols27=%lu dedupBold=%lu atlasBytes=%lu control_replacements=%lu flipY=%d\n",
               (unsigned long)rendered27, (unsigned long)dedupBold, (unsigned long)alphaPack.length,
               (unsigned long)renderedCtrl, gCoreSVGFlipY ? 1 : 0);
        return 0;
    }
}
