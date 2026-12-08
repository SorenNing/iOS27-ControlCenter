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

static PFN_CGSVGDocumentCreateFromData gSVGCreateFromData = NULL;
static PFN_CGSVGDocumentRelease gSVGRelease = NULL;
static PFN_CGSVGDocumentGetCanvasSize gSVGGetCanvasSize = NULL;
static PFN_CGContextDrawSVGDocument gSVGDraw = NULL;
static BOOL gCoreSVGFlipY = NO;

static const size_t kRasterDim = 384;

// Forward declarations for all static helpers
static BOOL LoadCoreSVG(void);
static NSData *SliceSVG(NSData *pack, NSDictionary *wtEntry, NSString *layerKey);
static CGImageRef RasterizeSVGWithKnockout(NSData *svgData, BOOL flipY);
static BOOL FindTightInkRect(CGImageRef img, CGRect *outRect);
static CGImageRef FitWhiteTemplate(CGImageRef srcImg, CGRect cropRect, int targetW, int targetH);
static void MeasureTopBottomInk(CGImageRef img, NSUInteger *outTop, NSUInteger *outBottom);
static BOOL WritePNGAndVerify(CGImageRef cgImg, NSString *outPath, NSUInteger *outNonZeroAlpha);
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

// Draws XML SVG where visible shapes are '#ffffff' and clear-behind knockouts are '#000000'.
// After source-over compositing on a clear buffer, premultiplied R equals exact anti-aliased
// template alpha (R_out = a_fg + R_prev*(1-a_fg) for white; R_out = R_prev*(1-a_ko) for black).
// Converting every pixel to premultiplied white (R, R, R, R) yields exact transparent cutouts.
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

    // Promote premultiplied R channel to premultiplied white (R, R, R, R)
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
    if (!any) return NO;
    if (outRect) {
        *outRect = CGRectMake((CGFloat)minX, (CGFloat)minY,
                              (CGFloat)(maxX - minX + 1), (CGFloat)(maxY - minY + 1));
    }
    return YES;
}

static CGImageRef FitWhiteTemplate(CGImageRef srcImg, CGRect cropRect, int targetW, int targetH) {
    if (!srcImg) return NULL;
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
        // Match native SF Symbol optical margins (~6.5% horizontal, ~10% vertical)
        // so Symbols/Controls/ templates (e.g. personalhotspot.slash) match sibling icons.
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
    // Use the exact same sharedCrop from 'all' so primary + secondary register at 0.0px error
    CGImageRef fitted = FitWhiteTemplate(layerRaw, sharedCrop, targetW, targetH);
    CGImageRelease(layerRaw);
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
        NSMutableDictionary *symIndex = [NSMutableDictionary dictionary];
        NSUInteger rendered27 = 0;

        for (NSString *sym in sortedSyms) {
            NSDictionary *symEntry = symbols[sym];
            CGImageRef imgReg = RenderSymbol(pack, symEntry, 4, 0, 0, 0);
            NSUInteger nzReg = 0;
            NSString *fileReg = [NSString stringWithFormat:@"%@@3x.png", sym];
            BOOL okReg = WritePNGAndVerify(imgReg, [sym27Dir stringByAppendingPathComponent:fileReg], &nzReg);
            size_t w = imgReg ? CGImageGetWidth(imgReg) : 0;
            size_t h = imgReg ? CGImageGetHeight(imgReg) : 0;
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
            if (imgReg) CGImageRelease(imgReg);
            if (!okReg || nzReg == 0) {
                fprintf(stderr, "ERROR: Failed/empty render for symbol: %s\n", sym.UTF8String);
                return 1;
            }

            NSString *fileBold = fileReg;
            CGImageRef imgBold = RenderSymbol(pack, symEntry, 7, 0, 0, 0);
            if (imgBold) {
                NSUInteger nzBold = 0;
                NSString *candBold = [NSString stringWithFormat:@"%@_bold@3x.png", sym];
                BOOL okBold = WritePNGAndVerify(imgBold, [sym27Dir stringByAppendingPathComponent:candBold], &nzBold);
                CGImageRelease(imgBold);
                if (okBold && nzBold > 0) fileBold = candBold;
            }

            symIndex[sym] = @{
                @"file": fileReg,
                @"boldFile": fileBold,
                @"width": @(w),
                @"height": @(h),
                @"nonZeroPixels": @(nzReg),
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
        NSData *idxData = [NSJSONSerialization dataWithJSONObject:indexObj
                                                          options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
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
            @"rendered_control_replacements": @(renderedCtrl),
            @"coresvg_flipy": @(gCoreSVGFlipY),
            @"controls": ctrlReport,
        };
        NSData *repData = [NSJSONSerialization dataWithJSONObject:rep
                                                          options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                            error:nil];
        [repData writeToFile:[outDir stringByAppendingPathComponent:@"glyphs27-report.json"] atomically:YES];
        printf("RENDER_27_GLYPHS_OK symbols27=%lu control_replacements=%lu flipY=%d\n",
               (unsigned long)rendered27, (unsigned long)renderedCtrl, gCoreSVGFlipY ? 1 : 0);
        return 0;
    }
}
