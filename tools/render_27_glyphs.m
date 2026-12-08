// Compile on macOS:
// xcrun clang -fobjc-arc -O2 -Wall -Wextra -Werror \
//   -F/System/Library/PrivateFrameworks \
//   -framework Foundation -framework CoreGraphics -framework ImageIO -framework CoreUI \
//   tools/render_27_glyphs.m -o build/render_27_glyphs
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <math.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>

typedef struct CGSVGDocument *CGSVGDocumentRef;
typedef CGSVGDocumentRef (*PFN_CGSVGDocumentCreateFromData)(CFDataRef, CFDictionaryRef);
typedef void (*PFN_CGSVGDocumentRelease)(CGSVGDocumentRef);
typedef CGSize (*PFN_CGSVGDocumentGetCanvasSize)(CGSVGDocumentRef);
typedef void (*PFN_CGContextDrawSVGDocument)(CGContextRef, CGSVGDocumentRef);

struct _renditionkeytoken {
    uint16_t identifier;
    uint16_t value;
};

@interface CUIThemeRendition : NSObject
- (instancetype)initWithCSIData:(NSData *)data forKey:(const struct _renditionkeytoken *)key version:(unsigned int)version;
- (CGSVGDocumentRef)svgDocument;
@end

@interface CUINamedVectorGlyph : NSObject
@property(readonly, nonatomic) CGRect contentBounds;
- (instancetype)initWithName:(NSString *)name
                 scaleFactor:(double)factor
                 deviceIdiom:(long long)idiom
                   pointSize:(double)pointSize
            continuousWeight:(double)weight
              continuousSize:(double)size
     interpolatedFromRegular:(CUIThemeRendition *)regular
                  ultralight:(CUIThemeRendition *)ultralight
                       black:(CUIThemeRendition *)black
                 fromCatalog:(id)catalog
                    themeRef:(unsigned long long)ref;
- (CGImageRef)rasterizeImageUsingScaleFactor:(double)factor forTargetSize:(CGSize)size;
- (CGImageRef)rasterizeImageUsingScaleFactor:(double)factor
                               forTargetSize:(CGSize)size
                           withPaletteColors:(NSArray *)colors;
@end

static PFN_CGSVGDocumentCreateFromData gSVGCreateFromData = NULL;
static PFN_CGSVGDocumentRelease gSVGRelease = NULL;
static PFN_CGSVGDocumentGetCanvasSize gSVGGetCanvasSize = NULL;
static PFN_CGContextDrawSVGDocument gSVGDraw = NULL;
static BOOL gCoreSVGFlipY = NO;

// Forward declarations for all static helpers
static BOOL LoadCoreSVG(void);
static NSData *SlicePack(NSData *pack, NSDictionary *wtEntry, NSString *offKey, NSString *lenKey);
static NSData *ClampCSITemplateVersion(NSData *csi);
static CGImageRef RasterizeViaCoreSVG(NSData *bvgData, BOOL flipY, size_t *outW, size_t *outH);
static CGImageRef RasterizeViaCoreUI(NSString *sym, NSData *pack, NSDictionary *symEntry, long long weight, long long gsize, double pt, int layerMode);
static CGImageRef CropAndFitWhiteTemplate(CGImageRef srcImg, int targetW, int targetH, BOOL tightCrop);
static CGImageRef CreateTransparentImage(int w, int h);
static void MeasureTopBottomInk(CGImageRef img, NSUInteger *outTop, NSUInteger *outBottom);
static BOOL WritePNGAndVerify(CGImageRef cgImg, NSString *outPath, NSUInteger *outNonZeroAlpha);
static BOOL ProbeOrientation(NSData *pack, NSDictionary *symbols);
static CGImageRef RenderSymbolImage(NSString *sym, NSData *pack, NSDictionary *symEntry,
                                    long long weight, long long gsize, double pt,
                                    int targetW, int targetH, int layerMode,
                                    NSUInteger *coreUIHits, NSUInteger *coreSVGHits);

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

static NSData *SlicePack(NSData *pack, NSDictionary *wtEntry, NSString *offKey, NSString *lenKey) {
    if (![wtEntry isKindOfClass:NSDictionary.class]) return nil;
    NSUInteger off = [wtEntry[offKey] unsignedIntegerValue];
    NSUInteger len = [wtEntry[lenKey] unsignedIntegerValue];
    if (len == 0 || off + len > pack.length) return nil;
    return [pack subdataWithRange:NSMakeRange(off, len)];
}

static NSData *ClampCSITemplateVersion(NSData *csi) {
    if (csi.length < 184) return csi;
    NSMutableData *mut = [csi mutableCopy];
    uint8_t *b = (uint8_t *)mut.mutableBytes;
    uint32_t infoLen = 0;
    memcpy(&infoLen, b + 168, 4);
    size_t end = 184 + (size_t)infoLen;
    if (end > mut.length) return csi;
    size_t pos = 184;
    while (pos + 8 <= end) {
        uint32_t sig = 0, sz = 0;
        memcpy(&sig, b + pos, 4);
        memcpy(&sz, b + pos + 4, 4);
        if (pos + 8 + sz > end) break;
        if (sig == 1018 && sz >= 20) {
            float ver = 0.0f;
            memcpy(&ver, b + pos + 8 + 16, 4);
            if (ver > 6.0f) {
                float clamped = 6.0f;
                memcpy(b + pos + 8 + 16, &clamped, 4);
            }
        }
        pos += 8 + sz;
    }
    return mut;
}

static CGImageRef RasterizeViaCoreSVG(NSData *bvgData, BOOL flipY, size_t *outW, size_t *outH) {
    if (!bvgData.length || !gSVGCreateFromData) return NULL;
    CGSVGDocumentRef doc = gSVGCreateFromData((__bridge CFDataRef)bvgData, NULL);
    if (!doc) return NULL;
    CGSize canvas = gSVGGetCanvasSize(doc);
    if (!isfinite(canvas.width) || !isfinite(canvas.height) || canvas.width <= 0.1 || canvas.height <= 0.1) {
        canvas = CGSizeMake(32.0, 32.0);
    }

    const size_t dim = 384;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, dim, dim, 8, dim * 4, cs,
                                             kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) {
        gSVGRelease(doc);
        return NULL;
    }
    CGContextClearRect(ctx, CGRectMake(0, 0, dim, dim));
    CGContextSetShouldAntialias(ctx, true);
    CGContextSetAllowsAntialiasing(ctx, true);

    double avail = (double)dim * 0.78;
    double scale = avail / fmax(canvas.width, canvas.height);
    double dw = canvas.width * scale;
    double dh = canvas.height * scale;
    double ox = ((double)dim - dw) * 0.5;
    double oy = ((double)dim - dh) * 0.5;

    CGContextSaveGState(ctx);
    if (flipY) {
        CGContextTranslateCTM(ctx, 0.0, (double)dim);
        CGContextScaleCTM(ctx, 1.0, -1.0);
    }
    CGContextTranslateCTM(ctx, ox, oy);
    CGContextScaleCTM(ctx, scale, scale);
    gSVGDraw(ctx, doc);
    CGContextRestoreGState(ctx);
    gSVGRelease(doc);

    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (outW) *outW = dim;
    if (outH) *outH = dim;
    return img;
}

static CGImageRef RasterizeViaCoreUI(NSString *sym, NSData *pack, NSDictionary *symEntry,
                                     long long weight, long long gsize, double pt, int layerMode) {
    Class rendCls = NSClassFromString(@"CUIThemeRendition");
    Class glyphCls = NSClassFromString(@"CUINamedVectorGlyph");
    if (!rendCls || !glyphCls) return NULL;

    NSData *regCSI = ClampCSITemplateVersion(SlicePack(pack, symEntry[@"regular"], @"csi_off", @"csi_len"));
    NSData *ultCSI = ClampCSITemplateVersion(SlicePack(pack, symEntry[@"ultralight"], @"csi_off", @"csi_len"));
    NSData *blkCSI = ClampCSITemplateVersion(SlicePack(pack, symEntry[@"black"], @"csi_off", @"csi_len"));
    if (!regCSI) return NULL;

    struct _renditionkeytoken keyReg[5] = {{1, 85}, {2, 59}, {26, 4}, {27, 1}, {0, 0}};
    struct _renditionkeytoken keyUlt[5] = {{1, 85}, {2, 59}, {26, 1}, {27, 1}, {0, 0}};
    struct _renditionkeytoken keyBlk[5] = {{1, 85}, {2, 59}, {26, 9}, {27, 1}, {0, 0}};

    CUIThemeRendition *rReg = [[rendCls alloc] initWithCSIData:regCSI forKey:keyReg version:17];
    CUIThemeRendition *rUlt = ultCSI ? [[rendCls alloc] initWithCSIData:ultCSI forKey:keyUlt version:17] : nil;
    CUIThemeRendition *rBlk = blkCSI ? [[rendCls alloc] initWithCSIData:blkCSI forKey:keyBlk version:17] : nil;
    if (!rReg) return NULL;

    SEL initSel = @selector(initWithName:scaleFactor:deviceIdiom:pointSize:continuousWeight:continuousSize:interpolatedFromRegular:ultralight:black:fromCatalog:themeRef:);
    if (![glyphCls instancesRespondToSelector:initSel]) return NULL;

    double cw = (double)weight;
    double cs = (double)(gsize > 0 ? gsize : 2);
    CUINamedVectorGlyph *glyph = [[glyphCls alloc] initWithName:sym
                                                    scaleFactor:3.0
                                                    deviceIdiom:0
                                                      pointSize:(pt > 1.0 ? pt : 28.0)
                                               continuousWeight:cw
                                                 continuousSize:cs
                                        interpolatedFromRegular:rReg
                                                     ultralight:rUlt
                                                          black:rBlk
                                                    fromCatalog:nil
                                                       themeRef:0];
    if (!glyph) return NULL;

    CGRect cb = glyph.contentBounds;
    if (!isfinite(cb.size.width) || !isfinite(cb.size.height) || cb.size.width <= 0.1 || cb.size.height <= 0.1) {
        cb = CGRectMake(0, 0, 32, 32);
    }

    CGImageRef raw = NULL;
    if (layerMode == 0) {
        raw = [glyph rasterizeImageUsingScaleFactor:3.0 forTargetSize:cb.size];
    } else if ([glyph respondsToSelector:@selector(rasterizeImageUsingScaleFactor:forTargetSize:withPaletteColors:)]) {
        CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
        const CGFloat whiteC[4] = {1.0, 1.0, 1.0, 1.0};
        const CGFloat clearC[4] = {0.0, 0.0, 0.0, 0.0};
        CGColorRef white = CGColorCreate(colorSpace, whiteC);
        CGColorRef clear = CGColorCreate(colorSpace, clearC);
        NSArray *palette = (layerMode == 1)
            ? @[(__bridge id)white, (__bridge id)clear, (__bridge id)clear]
            : @[(__bridge id)clear, (__bridge id)white, (__bridge id)white];
        raw = [glyph rasterizeImageUsingScaleFactor:3.0 forTargetSize:cb.size withPaletteColors:palette];
        CGColorRelease(white);
        CGColorRelease(clear);
        CGColorSpaceRelease(colorSpace);
    }
    if (!raw) return NULL;
    return CGImageRetain(raw);
}

static CGImageRef CropAndFitWhiteTemplate(CGImageRef srcImg, int targetW, int targetH, BOOL tightCrop) {
    if (!srcImg) return NULL;
    size_t sw = CGImageGetWidth(srcImg);
    size_t sh = CGImageGetHeight(srcImg);
    if (sw == 0 || sh == 0) return NULL;

    CGImageRef workImg = srcImg;
    CGImageRef cropped = NULL;

    if (tightCrop) {
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        uint8_t *buf = calloc(sw * sh * 4, 1);
        CGContextRef sctx = CGBitmapContextCreate(buf, sw, sh, 8, sw * 4, cs,
                                                  kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(cs);
        if (!sctx) { free(buf); return NULL; }
        CGContextDrawImage(sctx, CGRectMake(0, 0, sw, sh), srcImg);
        CGContextRelease(sctx);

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
        if (!any) return NULL;
        CGRect cropRect = CGRectMake((CGFloat)minX, (CGFloat)minY,
                                     (CGFloat)(maxX - minX + 1), (CGFloat)(maxY - minY + 1));
        cropped = CGImageCreateWithImageInRect(srcImg, cropRect);
        if (cropped) workImg = cropped;
    }

    size_t ww = CGImageGetWidth(workImg);
    size_t wh = CGImageGetHeight(workImg);
    int outW = targetW;
    int outH = targetH;
    int pad = 0;
    if (outW <= 0 || outH <= 0) {
        // Symbols27 canonical @3x template: max ink side 84px inside tight proportional canvas + 6px margin
        double maxSide = (double)(ww > wh ? ww : wh);
        double sc = 84.0 / (maxSide > 1.0 ? maxSide : 1.0);
        outW = (int)llround((double)ww * sc) + 12;
        outH = (int)llround((double)wh * sc) + 12;
        if (outW < 24) outW = 24;
        if (outH < 24) outH = 24;
        pad = 6;
    } else {
        pad = 1;
    }

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)outW, (size_t)outH, 8, (size_t)outW * 4, cs,
                                             kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) {
        if (cropped) CGImageRelease(cropped);
        return NULL;
    }
    CGContextClearRect(ctx, CGRectMake(0, 0, outW, outH));
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);

    double availW = (double)(outW - pad * 2);
    double availH = (double)(outH - pad * 2);
    if (availW < 1.0) availW = (double)outW;
    if (availH < 1.0) availH = (double)outH;
    double sx = availW / (double)ww;
    double sy = availH / (double)wh;
    double sc = (sx < sy) ? sx : sy;
    double dw = (double)ww * sc;
    double dh = (double)wh * sc;
    CGRect drawRect = CGRectMake(((double)outW - dw) * 0.5, ((double)outH - dh) * 0.5, dw, dh);

    CGContextClipToMask(ctx, drawRect, workImg);
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, outW, outH));

    CGImageRef finalImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (cropped) CGImageRelease(cropped);
    return finalImg;
}

static CGImageRef CreateTransparentImage(int w, int h) {
    if (w <= 0) w = 32;
    if (h <= 0) h = 32;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)w, (size_t)h, 8, (size_t)w * 4, cs,
                                             kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return NULL;
    CGContextClearRect(ctx, CGRectMake(0, 0, w, h));
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return img;
}

static void MeasureTopBottomInk(CGImageRef img, NSUInteger *outTop, NSUInteger *outBottom) {
    size_t w = CGImageGetWidth(img);
    size_t h = CGImageGetHeight(img);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    uint8_t *buf = calloc(w * h * 4, 1);
    CGContextRef ctx = CGBitmapContextCreate(buf, w, h, 8, w * 4, cs,
                                             kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), img);
    CGContextRelease(ctx);
    NSUInteger top = 0, bottom = 0;
    size_t mid = h / 2;
    for (size_t y = 0; y < h; y++) {
        for (size_t x = 0; x < w; x++) {
            // In CGBitmapContext raw memory, row 0 is TOP of PNG image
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

static BOOL WritePNGAndVerify(CGImageRef cgImg, NSString *outPath, NSUInteger *outNonZeroAlpha) {
    if (!cgImg) return NO;
    size_t w = CGImageGetWidth(cgImg);
    size_t h = CGImageGetHeight(cgImg);
    if (w == 0 || h == 0) return NO;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    uint8_t *buf = calloc(w * h * 4, 1);
    CGContextRef ctx = CGBitmapContextCreate(buf, w, h, 8, w * 4, cs,
                                             kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) { free(buf); return NO; }
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cgImg);
    CGContextRelease(ctx);
    NSUInteger nonZero = 0;
    for (size_t i = 0; i < w * h; i++) {
        if (buf[i * 4 + 3] > 8) nonZero++;
    }
    free(buf);
    if (outNonZeroAlpha) *outNonZeroAlpha = nonZero;

    NSString *dir = [outPath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSURL *u = [NSURL fileURLWithPath:outPath];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)u, CFSTR("public.png"), 1, NULL);
    if (!dest) return NO;
    CGImageDestinationAddImage(dest, cgImg, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    return ok;
}

static BOOL ProbeOrientation(NSData *pack, NSDictionary *symbols) {
    NSDictionary *wifiEntry = symbols[@"wifi"];
    NSData *wifiBVG = SlicePack(pack, wifiEntry[@"regular"], @"bvg_off", @"bvg_len");
    if (!wifiBVG) {
        fprintf(stderr, "ERROR: Missing wifi BVG for orientation probe\n");
        return NO;
    }
    CGImageRef raw0 = RasterizeViaCoreSVG(wifiBVG, NO, NULL, NULL);
    if (!raw0) {
        fprintf(stderr, "ERROR: CoreSVG failed to decode wifi BVG\n");
        return NO;
    }
    CGImageRef fit0 = CropAndFitWhiteTemplate(raw0, 96, 96, YES);
    CGImageRelease(raw0);
    if (!fit0) return NO;
    NSUInteger top0 = 0, bot0 = 0;
    MeasureTopBottomInk(fit0, &top0, &bot0);
    CGImageRelease(fit0);

    if (top0 > bot0) {
        gCoreSVGFlipY = NO;
        printf("ORIENTATION_PROBE wifi flipY=0 topInk=%lu bottomInk=%lu\n", (unsigned long)top0, (unsigned long)bot0);
        return YES;
    }
    CGImageRef raw1 = RasterizeViaCoreSVG(wifiBVG, YES, NULL, NULL);
    if (!raw1) return NO;
    CGImageRef fit1 = CropAndFitWhiteTemplate(raw1, 96, 96, YES);
    CGImageRelease(raw1);
    if (!fit1) return NO;
    NSUInteger top1 = 0, bot1 = 0;
    MeasureTopBottomInk(fit1, &top1, &bot1);
    CGImageRelease(fit1);

    if (top1 > bot1) {
        gCoreSVGFlipY = YES;
        printf("ORIENTATION_PROBE wifi flipY=1 topInk=%lu bottomInk=%lu\n", (unsigned long)top1, (unsigned long)bot1);
        return YES;
    }
    fprintf(stderr, "ERROR: Orientation probe failed (top0=%lu bot0=%lu top1=%lu bot1=%lu)\n",
            (unsigned long)top0, (unsigned long)bot0, (unsigned long)top1, (unsigned long)bot1);
    return NO;
}

static CGImageRef RenderSymbolImage(NSString *sym, NSData *pack, NSDictionary *symEntry,
                                    long long weight, long long gsize, double pt,
                                    int targetW, int targetH, int layerMode,
                                    NSUInteger *coreUIHits, NSUInteger *coreSVGHits) {
    // Tier 1: Try CoreUI CUIThemeRendition -> CUINamedVectorGlyph (true 3-master interpolation + hierarchical layers)
    CGImageRef cuiImg = RasterizeViaCoreUI(sym, pack, symEntry, weight, gsize, pt, layerMode);
    if (cuiImg) {
        if (layerMode == 2) {
            // Check if secondary layer has ink; if empty, return transparent targetW x targetH
            NSUInteger top = 0, bot = 0;
            MeasureTopBottomInk(cuiImg, &top, &bot);
            if (top + bot == 0) {
                CGImageRelease(cuiImg);
                if (coreUIHits) (*coreUIHits)++;
                return CreateTransparentImage(targetW, targetH);
            }
        }
        // Preserve alignment canvas for hierarchical primary/secondary pairs so layers register identically
        BOOL tight = (layerMode == 0 && targetW <= 0);
        CGImageRef fitted = CropAndFitWhiteTemplate(cuiImg, targetW, targetH, tight);
        CGImageRelease(cuiImg);
        if (fitted) {
            if (coreUIHits) (*coreUIHits)++;
            return fitted;
        }
    }

    // Tier 2: Direct CoreSVG rendering of raw iOS 27.3 BVG vector payload
    if (layerMode == 2) {
        if (coreSVGHits) (*coreSVGHits)++;
        return CreateTransparentImage(targetW, targetH);
    }
    NSDictionary *wtEntry = (weight >= 6 && symEntry[@"black"]) ? symEntry[@"black"] : symEntry[@"regular"];
    NSData *bvgData = SlicePack(pack, wtEntry, @"bvg_off", @"bvg_len");
    if (!bvgData) return NULL;
    CGImageRef raw = RasterizeViaCoreSVG(bvgData, gCoreSVGFlipY, NULL, NULL);
    if (!raw) return NULL;
    CGImageRef fitted = CropAndFitWhiteTemplate(raw, targetW, targetH, YES);
    CGImageRelease(raw);
    if (fitted && coreSVGHits) (*coreSVGHits)++;
    return fitted;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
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
        NSString *packPath = [glyphsDir stringByAppendingPathComponent:@"glyphs_bvg.bin"];
        NSError *err = nil;
        NSData *mdata = [NSData dataWithContentsOfFile:manifestPath];
        NSDictionary *manifest = mdata ? [NSJSONSerialization JSONObjectWithData:mdata options:0 error:&err] : nil;
        NSData *pack = [NSData dataWithContentsOfFile:packPath];
        if (![manifest isKindOfClass:NSDictionary.class] || !pack.length) {
            fprintf(stderr, "ERROR: Failed loading manifest or glyphs_bvg.bin\n");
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
        NSMutableDictionary *symIndex = [NSMutableDictionary dictionary];
        NSUInteger rendered27 = 0, coreUIHits = 0, coreSVGHits = 0;

        for (NSString *sym in sortedSyms) {
            NSDictionary *symEntry = symbols[sym];
            CGImageRef imgMed = RenderSymbolImage(sym, pack, symEntry, 5, 2, 28.0, 0, 0, 0, &coreUIHits, &coreSVGHits);
            NSUInteger nzMed = 0;
            NSString *fileMed = [NSString stringWithFormat:@"%@@3x.png", sym];
            BOOL okMed = WritePNGAndVerify(imgMed, [sym27Dir stringByAppendingPathComponent:fileMed], &nzMed);
            size_t w = imgMed ? CGImageGetWidth(imgMed) : 0;
            size_t h = imgMed ? CGImageGetHeight(imgMed) : 0;
            if ([sym isEqualToString:@"wifi"] && imgMed) {
                NSUInteger t = 0, b = 0;
                MeasureTopBottomInk(imgMed, &t, &b);
                if (t <= b) {
                    fprintf(stderr, "ERROR: Final wifi render upside-down (top=%lu bot=%lu)\n", (unsigned long)t, (unsigned long)b);
                    CGImageRelease(imgMed);
                    return 1;
                }
            }
            if (imgMed) CGImageRelease(imgMed);
            if (!okMed || nzMed == 0) {
                fprintf(stderr, "ERROR: Failed/empty render for symbol: %s\n", sym.UTF8String);
                return 1;
            }

            NSString *fileBold = fileMed;
            CGImageRef imgBold = RenderSymbolImage(sym, pack, symEntry, 7, 2, 28.0, 0, 0, 0, &coreUIHits, &coreSVGHits);
            if (imgBold) {
                NSUInteger nzBold = 0;
                NSString *candBold = [NSString stringWithFormat:@"%@_bold@3x.png", sym];
                BOOL okBold = WritePNGAndVerify(imgBold, [sym27Dir stringByAppendingPathComponent:candBold], &nzBold);
                CGImageRelease(imgBold);
                if (okBold && nzBold > 0) fileBold = candBold;
            }

            symIndex[sym] = @{
                @"file": fileMed,
                @"boldFile": fileBold,
                @"width": @(w),
                @"height": @(h),
                @"nonZeroPixels": @(nzMed),
            };
            rendered27++;
        }

        NSDictionary *indexObj = @{
            @"source_firmware": manifest[@"source_firmware"] ?: @"iPhone16,2_27.3_24C5058a",
            @"sfsymbols_release": manifest[@"sfsymbols_release"] ?: @"2026.3 (iOS 27.3)",
            @"count": @(rendered27),
            @"aliases": manifest[@"aliases"] ?: @{},
            @"symbols": symIndex,
        };
        NSData *idxData = [NSJSONSerialization dataWithJSONObject:indexObj options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
        [idxData writeToFile:[sym27Dir stringByAppendingPathComponent:@"index.json"] atomically:YES];

        NSData *sdata = [NSData dataWithContentsOfFile:specPath];
        NSArray *specs = sdata ? [NSJSONSerialization JSONObjectWithData:sdata options:0 error:&err] : nil;
        if (![specs isKindOfClass:NSArray.class]) {
            fprintf(stderr, "ERROR: Invalid baseline symbols spec\n");
            return 1;
        }
        NSString *symOutDir = [outDir stringByAppendingPathComponent:@"SymbolsReplacement"];
        NSUInteger renderedCtrl = 0, secondaryEmpty = 0;
        NSMutableArray *ctrlReport = [NSMutableArray array];

        for (NSDictionary *item in specs) {
            NSString *relPath = item[@"rel_path"];
            NSString *sym = item[@"symbol"];
            int targetW = [item[@"width"] intValue];
            int targetH = [item[@"height"] intValue];
            long long weight = [item[@"weight"] longLongValue];
            long long gsize = [item[@"size"] longLongValue];
            double pt = [item[@"point_size"] doubleValue];
            int layerMode = [item[@"layer_mode"] intValue];

            NSDictionary *symEntry = symbols[sym];
            if (!symEntry) {
                fprintf(stderr, "ERROR: Missing control symbol in manifest: %s (%s)\n", relPath.UTF8String, sym.UTF8String);
                return 1;
            }
            CGImageRef img = RenderSymbolImage(sym, pack, symEntry, weight, gsize, pt, targetW, targetH, layerMode, &coreUIHits, &coreSVGHits);
            NSUInteger nz = 0;
            NSString *dst = [symOutDir stringByAppendingPathComponent:relPath];
            BOOL ok = WritePNGAndVerify(img, dst, &nz);
            if (img) CGImageRelease(img);
            if (!ok) {
                fprintf(stderr, "ERROR: Failed writing %s\n", relPath.UTF8String);
                return 1;
            }
            if (nz == 0 && layerMode == 2) {
                secondaryEmpty++;
            } else if (nz == 0) {
                fprintf(stderr, "ERROR: Empty primary/all render for %s (%s)\n", relPath.UTF8String, sym.UTF8String);
                return 1;
            }
            [ctrlReport addObject:@{@"rel_path": relPath, @"symbol": sym, @"w": @(targetW), @"h": @(targetH), @"nonZero": @(nz)}];
            renderedCtrl++;
        }

        NSDictionary *rep = @{
            @"rendered_symbols27": @(rendered27),
            @"rendered_control_replacements": @(renderedCtrl),
            @"secondary_empty": @(secondaryEmpty),
            @"coreui_hits": @(coreUIHits),
            @"coresvg_hits": @(coreSVGHits),
            @"coresvg_flipy": @(gCoreSVGFlipY),
            @"controls": ctrlReport,
        };
        NSData *repData = [NSJSONSerialization dataWithJSONObject:rep options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
        [repData writeToFile:[outDir stringByAppendingPathComponent:@"glyphs27-report.json"] atomically:YES];
        printf("RENDER_27_GLYPHS_OK symbols27=%lu control_replacements=%lu secondary_empty=%lu coreui=%lu coresvg=%lu flipY=%d\n",
               (unsigned long)rendered27, (unsigned long)renderedCtrl, (unsigned long)secondaryEmpty,
               (unsigned long)coreUIHits, (unsigned long)coreSVGHits, gCoreSVGFlipY ? 1 : 0);
        return 0;
    }
}
