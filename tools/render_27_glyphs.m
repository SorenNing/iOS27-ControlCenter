// Compile on macOS:
// clang -fobjc-arc -O2 -Wall -Wextra -Werror -F/System/Library/PrivateFrameworks \
//   -framework Foundation -framework CoreGraphics -framework ImageIO -framework CoreUI \
//   tools/render_27_glyphs.m -o build/render_27_glyphs
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>

@interface CUINamedVectorGlyph : NSObject
@property(readonly, nonatomic) CGRect contentBounds;
@property(readonly, nonatomic) CGRect alignmentRect;
- (CGImageRef)rasterizeImageUsingScaleFactor:(double)factor forTargetSize:(CGSize)size;
- (CGImageRef)rasterizeImageUsingScaleFactor:(double)factor
                               forTargetSize:(CGSize)size
                           withPaletteColors:(NSArray *)colors;
- (CGImageRef)rasterizeImageUsingScaleFactor:(double)factor
                               forTargetSize:(CGSize)size
                    withHierarchyColorResolver:(CGColorRef (^)(NSUInteger hierarchyLevel, NSUInteger count))resolver;
- (void)drawInContext:(CGContextRef)ctx;
@end

@interface CUICatalog : NSObject
- (instancetype)initWithURL:(NSURL *)url error:(NSError **)error;
- (CUINamedVectorGlyph *)namedVectorGlyphWithName:(NSString *)name
                                      scaleFactor:(double)factor
                                      deviceIdiom:(long long)idiom
                                  layoutDirection:(long long)direction
                                        glyphSize:(long long)size
                                      glyphWeight:(long long)weight
                                   glyphPointSize:(double)pointSize
                                   appearanceName:(NSString *)appearance;
@end

static BOOL WritePNGAndVerify(CGImageRef cgImg, NSString *outPath, NSUInteger *outNonZeroAlpha);
static CGImageRef RenderGlyphFit(CUINamedVectorGlyph *glyph, int targetW, int targetH, int layerMode);
static CUINamedVectorGlyph *LookupGlyph(NSArray<CUICatalog *> *catalogs, NSString *name, long long weight, long long size, double pt);

static CUINamedVectorGlyph *LookupGlyph(NSArray<CUICatalog *> *catalogs, NSString *name, long long weight, long long size, double pt) {
    for (CUICatalog *cat in catalogs) {
        CUINamedVectorGlyph *g = [cat namedVectorGlyphWithName:name
                                                   scaleFactor:3.0
                                                   deviceIdiom:0
                                               layoutDirection:0
                                                     glyphSize:size
                                                   glyphWeight:weight
                                                glyphPointSize:pt
                                                appearanceName:nil];
        if (g) return g;
    }
    return nil;
}

static CGImageRef RenderGlyphFit(CUINamedVectorGlyph *glyph, int targetW, int targetH, int layerMode) {
    // layerMode: 0=all, 1=primary, 2=secondary
    CGRect cb = glyph.contentBounds;
    if (cb.size.width <= 0.1 || cb.size.height <= 0.1) {
        cb = CGRectMake(0, 0, 32, 32);
    }
    CGSize renderPtSize = cb.size;
    CGImageRef raw = NULL;
    if (layerMode == 0) {
        raw = [glyph rasterizeImageUsingScaleFactor:3.0 forTargetSize:renderPtSize];
    } else {
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        const CGFloat whiteC[4] = {1.0, 1.0, 1.0, 1.0};
        const CGFloat clearC[4] = {0.0, 0.0, 0.0, 0.0};
        CGColorRef white = CGColorCreate(cs, whiteC);
        CGColorRef clear = CGColorCreate(cs, clearC);
        if ([glyph respondsToSelector:@selector(rasterizeImageUsingScaleFactor:forTargetSize:withPaletteColors:)]) {
            NSArray *palette = (layerMode == 1)
                ? @[(__bridge id)white, (__bridge id)clear, (__bridge id)clear]
                : @[(__bridge id)clear, (__bridge id)white, (__bridge id)white];
            raw = [glyph rasterizeImageUsingScaleFactor:3.0 forTargetSize:renderPtSize withPaletteColors:palette];
        } else if ([glyph respondsToSelector:@selector(rasterizeImageUsingScaleFactor:forTargetSize:withHierarchyColorResolver:)]) {
            raw = [glyph rasterizeImageUsingScaleFactor:3.0
                                          forTargetSize:renderPtSize
                             withHierarchyColorResolver:^CGColorRef(NSUInteger level, NSUInteger count) {
                                 (void)count;
                                 if (layerMode == 1) return (level == 0) ? white : clear;
                                 return (level >= 1) ? white : clear;
                             }];
        }
        CGColorRelease(white);
        CGColorRelease(clear);
        CGColorSpaceRelease(cs);
    }
    if (!raw) {
        raw = [glyph rasterizeImageUsingScaleFactor:3.0 forTargetSize:renderPtSize];
    }
    if (!raw) return NULL;

    size_t rw = CGImageGetWidth(raw);
    size_t rh = CGImageGetHeight(raw);
    int outW = (targetW > 0) ? targetW : (int)rw;
    int outH = (targetH > 0) ? targetH : (int)rh;
    if (outW <= 0) outW = 96;
    if (outH <= 0) outH = 96;

    // Extract monochrome alpha into crisp white-tinted RGBA template image centered in outW x outH
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)outW, (size_t)outH, 8, (size_t)outW * 4,
                                             cs, kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
    CGColorSpaceRelease(cs);
    if (!ctx) return NULL;

    CGContextClearRect(ctx, CGRectMake(0, 0, outW, outH));
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);

    CGRect drawRect;
    if (targetW > 0 && targetH > 0 && rw > 0 && rh > 0) {
        double sx = (double)outW / (double)rw;
        double sy = (double)outH / (double)rh;
        double sc = (sx < sy) ? sx : sy;
        double dw = (double)rw * sc;
        double dh = (double)rh * sc;
        drawRect = CGRectMake(((double)outW - dw) * 0.5, ((double)outH - dh) * 0.5, dw, dh);
    } else {
        drawRect = CGRectMake(0, 0, outW, outH);
    }

    // Draw raw glyph as alpha mask filled with pure white so template tinting is spotless
    CGContextClipToMask(ctx, drawRect, raw);
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, outW, outH));

    CGImageRef finalImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return finalImg;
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

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 4) {
            fprintf(stderr, "Usage: %s <glyphs27_dir> <baseline_symbols_spec.json> <out_build_dir>\n", argv[0]);
            return 2;
        }
        NSString *glyphsDir = [NSString stringWithUTF8String:argv[1]];
        NSString *specPath = [NSString stringWithUTF8String:argv[2]];
        NSString *outDir = [NSString stringWithUTF8String:argv[3]];

        NSString *pubPath = [glyphsDir stringByAppendingPathComponent:@"iOS27GlyphsPublic.car"];
        NSString *privPath = [glyphsDir stringByAppendingPathComponent:@"iOS27GlyphsPrivate.car"];
        NSString *manifestPath = [glyphsDir stringByAppendingPathComponent:@"symbols_manifest.json"];

        NSError *err = nil;
        CUICatalog *pubCat = [[CUICatalog alloc] initWithURL:[NSURL fileURLWithPath:pubPath] error:&err];
        if (!pubCat) {
            fprintf(stderr, "ERROR: Failed to open iOS27GlyphsPublic.car: %s\n", err.description.UTF8String);
            return 1;
        }
        err = nil;
        CUICatalog *privCat = [[CUICatalog alloc] initWithURL:[NSURL fileURLWithPath:privPath] error:&err];
        if (!privCat) {
            fprintf(stderr, "ERROR: Failed to open iOS27GlyphsPrivate.car: %s\n", err.description.UTF8String);
            return 1;
        }
        NSArray<CUICatalog *> *catalogs = @[pubCat, privCat];

        NSData *mdata = [NSData dataWithContentsOfFile:manifestPath];
        NSDictionary *manifest = [NSJSONSerialization JSONObjectWithData:mdata options:0 error:&err];
        if (![manifest isKindOfClass:NSDictionary.class]) {
            fprintf(stderr, "ERROR: Invalid manifest JSON\n");
            return 1;
        }

        NSMutableSet<NSString *> *allSyms = [NSMutableSet set];
        [allSyms addObjectsFromArray:[(NSDictionary *)manifest[@"public"][@"symbols"] allKeys]];
        [allSyms addObjectsFromArray:[(NSDictionary *)manifest[@"private"][@"symbols"] allKeys]];
        NSArray<NSString *> *sortedSyms = [[allSyms allObjects] sortedArrayUsingSelector:@selector(compare:)];

        NSString *sym27Dir = [outDir stringByAppendingPathComponent:@"Symbols27"];
        NSMutableDictionary *symIndex = [NSMutableDictionary dictionary];
        NSUInteger rendered27 = 0;

        for (NSString *sym in sortedSyms) {
            // Render Medium (weight=5) and Bold (weight=7) crisp @3x 28pt templates
            CUINamedVectorGlyph *gMed = LookupGlyph(catalogs, sym, 5, 2, 28.0);
            CUINamedVectorGlyph *gBold = LookupGlyph(catalogs, sym, 7, 2, 28.0);
            if (!gMed) {
                fprintf(stderr, "ERROR: Missing 27.3 vector glyph for symbol: %s\n", sym.UTF8String);
                return 1;
            }
            CGImageRef imgMed = RenderGlyphFit(gMed, 0, 0, 0);
            NSUInteger nzMed = 0;
            NSString *fileMed = [NSString stringWithFormat:@"%@@3x.png", sym];
            BOOL okMed = WritePNGAndVerify(imgMed, [sym27Dir stringByAppendingPathComponent:fileMed], &nzMed);
            size_t w = imgMed ? CGImageGetWidth(imgMed) : 0;
            size_t h = imgMed ? CGImageGetHeight(imgMed) : 0;
            if (imgMed) CGImageRelease(imgMed);
            if (!okMed || nzMed == 0) {
                fprintf(stderr, "ERROR: Empty render for symbol: %s\n", sym.UTF8String);
                return 1;
            }

            NSString *fileBold = fileMed;
            if (gBold) {
                CGImageRef imgBold = RenderGlyphFit(gBold, 0, 0, 0);
                NSUInteger nzBold = 0;
                NSString *candBold = [NSString stringWithFormat:@"%@_bold@3x.png", sym];
                BOOL okBold = WritePNGAndVerify(imgBold, [sym27Dir stringByAppendingPathComponent:candBold], &nzBold);
                if (imgBold) CGImageRelease(imgBold);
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

        // Write Symbols27/index.json including aliases
        NSDictionary *indexObj = @{
            @"source_firmware": manifest[@"source_firmware"] ?: @"iPhone16,2_27.3_24C5058a",
            @"sfsymbols_release": manifest[@"sfsymbols_release"] ?: @"2026.3 (iOS 27.3)",
            @"count": @(rendered27),
            @"aliases": manifest[@"aliases"] ?: @{},
            @"symbols": symIndex,
        };
        NSData *idxData = [NSJSONSerialization dataWithJSONObject:indexObj options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
        [idxData writeToFile:[sym27Dir stringByAppendingPathComponent:@"index.json"] atomically:YES];

        // Now render CC18 baseline Symbols/ & Symbols/Controls/ replacement PNGs matching exact target sizes
        NSData *sdata = [NSData dataWithContentsOfFile:specPath];
        NSArray *specs = [NSJSONSerialization JSONObjectWithData:sdata options:0 error:&err];
        if (![specs isKindOfClass:NSArray.class]) {
            fprintf(stderr, "ERROR: Invalid baseline symbols spec\n");
            return 1;
        }
        NSString *symOutDir = [outDir stringByAppendingPathComponent:@"SymbolsReplacement"];
        NSUInteger renderedCtrl = 0;
        NSUInteger skippedSecondaryEmpty = 0;
        NSMutableArray *ctrlReport = [NSMutableArray array];

        for (NSDictionary *item in specs) {
            NSString *relPath = item[@"rel_path"];
            NSString *sym = item[@"symbol"];
            int targetW = [item[@"width"] intValue];
            int targetH = [item[@"height"] intValue];
            long long weight = [item[@"weight"] longLongValue];
            long long gsize = [item[@"size"] longLongValue];
            double pt = [item[@"point_size"] doubleValue];
            int layerMode = [item[@"layer_mode"] intValue]; // 0=all, 1=primary, 2=secondary

            CUINamedVectorGlyph *g = LookupGlyph(catalogs, sym, weight, gsize, pt);
            if (!g) {
                fprintf(stderr, "ERROR: Missing control glyph for %s (%s)\n", relPath.UTF8String, sym.UTF8String);
                return 1;
            }
            CGImageRef img = RenderGlyphFit(g, targetW, targetH, layerMode);
            NSUInteger nz = 0;
            NSString *dst = [symOutDir stringByAppendingPathComponent:relPath];
            BOOL ok = WritePNGAndVerify(img, dst, &nz);
            if (img) CGImageRelease(img);
            if (!ok) {
                fprintf(stderr, "ERROR: Failed writing %s\n", relPath.UTF8String);
                return 1;
            }
            if (nz == 0 && layerMode == 2) {
                // Monochrome-only symbol has no secondary layer; keep transparent secondary cleanly.
                skippedSecondaryEmpty++;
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
            @"secondary_empty": @(skippedSecondaryEmpty),
            @"controls": ctrlReport,
        };
        NSData *repData = [NSJSONSerialization dataWithJSONObject:rep options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
        [repData writeToFile:[outDir stringByAppendingPathComponent:@"glyphs27-report.json"] atomically:YES];
        printf("RENDER_27_GLYPHS_OK symbols27=%lu control_replacements=%lu secondary_empty=%lu\n",
               (unsigned long)rendered27, (unsigned long)renderedCtrl, (unsigned long)skippedSecondaryEmpty);
        return 0;
    }
}
