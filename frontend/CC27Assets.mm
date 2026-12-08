#import "CC27Assets.h"
#import <CoreGraphics/CoreGraphics.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <math.h>

// Forward declarations
static UIImage *CC27PrivateOrPublicSymbol(NSString *name, CGFloat pt, UIImageSymbolWeight weight);
static UIImage * _Nullable CC27RenderPDFNamed(NSString *pdfName, CGFloat pt);
static UIView *CC27InvokeMaterialFactory(NSString *selectorName);

static UIView *CC27InvokeMaterialFactory(NSString *selectorName) {
    Class ccMatCls = NSClassFromString(@"CCUIControlCenterMaterialView");
    SEL sel = NSSelectorFromString(selectorName);
    if (ccMatCls && [ccMatCls respondsToSelector:sel]) {
        id v = ((id (*)(id, SEL))objc_msgSend)(ccMatCls, sel);
        if ([v isKindOfClass:UIView.class]) {
            UIView *view = (UIView *)v;
            view.userInteractionEnabled = NO;
            return view;
        }
    }
    return nil;
}

UIView *CC27CreateNativePlatterView(void) {
    UIView *v = CC27InvokeMaterialFactory(@"controlCenterModuleBackgroundMaterial");
    if (v) return v;
    v = CC27InvokeMaterialFactory(@"controlCenterDarkMaterial");
    if (v) return v;

    // Fallback to native MTMaterialView(recipe=4 / modules)
    Class mtCls = NSClassFromString(@"MTMaterialView");
    SEL namedSel = NSSelectorFromString(@"materialViewWithRecipeNamed:inBundle:options:initialWeighting:scaleAdjustment:");
    if (mtCls && [mtCls respondsToSelector:namedSel]) {
        id mv = ((id (*)(id, SEL, id, id, NSUInteger, CGFloat, id))objc_msgSend)(
            mtCls, namedSel, @"modules", nil, 0, 1.0, nil);
        if ([mv isKindOfClass:UIView.class]) {
            ((UIView *)mv).userInteractionEnabled = NO;
            return (UIView *)mv;
        }
    }

    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark]];
    blur.userInteractionEnabled = NO;
    return blur;
}

UIView *CC27CreateNativeDarkMaterialView(void) {
    UIView *v = CC27InvokeMaterialFactory(@"controlCenterDarkMaterial");
    if (v) return v;
    return CC27CreateNativePlatterView();
}

UIView *CC27CreateNativeLightFillView(void) {
    UIView *v = CC27InvokeMaterialFactory(@"controlCenterLightFill");
    if (v) return v;
    UIView *fallback = [[UIView alloc] initWithFrame:CGRectZero];
    fallback.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    fallback.userInteractionEnabled = NO;
    return fallback;
}

NSBundle *CC27AssetsBundle(void) {
    static NSBundle *sBundle = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableArray<NSString *> *candidates = [NSMutableArray array];
        Dl_info info = {};
        if (dladdr((const void *)&CC27AssetsBundle, &info) && info.dli_fname) {
            NSString *dylibPath = [NSString stringWithUTF8String:info.dli_fname];
            NSRange r = [dylibPath rangeOfString:@"/Library/"];
            if (r.location != NSNotFound) {
                NSString *root = [dylibPath substringToIndex:r.location];
                [candidates addObject:[root stringByAppendingPathComponent:@"Library/Application Support/iOS27ControlCenter/CC27Assets.bundle"]];
            }
        }
        [candidates addObject:@"/var/jb/Library/Application Support/iOS27ControlCenter/CC27Assets.bundle"];
        [candidates addObject:@"/Library/Application Support/iOS27ControlCenter/CC27Assets.bundle"];

        for (NSString *path in candidates) {
            if ([NSFileManager.defaultManager fileExistsAtPath:path]) {
                sBundle = [NSBundle bundleWithPath:path];
                if (sBundle) break;
            }
        }
    });
    return sBundle;
}

static UIImage *CC27PrivateOrPublicSymbol(NSString *name, CGFloat pt, UIImageSymbolWeight weight) {
    if (!name.length) return nil;
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:pt weight:weight];
    UIImage *img = [UIImage systemImageNamed:name withConfiguration:cfg];
    if (img) return img;
    SEL privSel = NSSelectorFromString(@"_systemImageNamed:withConfiguration:");
    if ([UIImage respondsToSelector:privSel]) {
        img = ((id (*)(id, SEL, id, id))objc_msgSend)(UIImage.class, privSel, name, cfg);
        if (img) return img;
    }
    SEL privPlain = NSSelectorFromString(@"_systemImageNamed:");
    if ([UIImage respondsToSelector:privPlain]) {
        img = ((id (*)(id, SEL, id))objc_msgSend)(UIImage.class, privPlain, name);
        if (img) return [img imageWithConfiguration:cfg];
    }
    return nil;
}

static UIImage *CC27RenderPDFNamed(NSString *pdfName, CGFloat pt) {
    if (!pdfName.length) return nil;
    NSBundle *b = CC27AssetsBundle();
    if (!b) return nil;
    NSString *path = [[b bundlePath] stringByAppendingPathComponent:[@"Icons/" stringByAppendingString:pdfName]];
    if (![NSFileManager.defaultManager isReadableFileAtPath:path]) return nil;

    NSURL *url = [NSURL fileURLWithPath:path];
    CGPDFDocumentRef doc = CGPDFDocumentCreateWithURL((__bridge CFURLRef)url);
    if (!doc) return nil;
    CGPDFPageRef page = CGPDFDocumentGetPage(doc, 1);
    if (!page) {
        CGPDFDocumentRelease(doc);
        return nil;
    }
    CGRect box = CGPDFPageGetBoxRect(page, kCGPDFMediaBox);
    if (box.size.width <= 0.0 || box.size.height <= 0.0) {
        CGPDFDocumentRelease(doc);
        return nil;
    }
    CGFloat scale = pt / MAX(box.size.width, box.size.height);
    CGSize outSize = CGSizeMake(ceil(box.size.width * scale), ceil(box.size.height * scale));
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:outSize format:fmt];
    UIImage *img = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGContextTranslateCTM(c, 0.0, outSize.height);
        CGContextScaleCTM(c, scale, -scale);
        CGContextTranslateCTM(c, -box.origin.x, -box.origin.y);
        CGContextDrawPDFPage(c, page);
    }];
    CGPDFDocumentRelease(doc);
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

UIImage *CC27RenderBluetoothGlyph(CGFloat pt) {
    UIImage *priv = CC27PrivateOrPublicSymbol(@"bluetooth", pt, UIImageSymbolWeightSemibold);
    if (priv) return priv;

    CGSize sz = CGSizeMake(pt, pt);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    UIImage *img = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGContextSetStrokeColorWithColor(c, UIColor.whiteColor.CGColor);
        CGContextSetLineWidth(c, MAX(pt * 0.095, 1.8));
        CGContextSetLineCap(c, kCGLineCapRound);
        CGContextSetLineJoin(c, kCGLineJoinRound);

        CGFloat cx = pt * 0.48;
        CGFloat topY = pt * 0.12;
        CGFloat botY = pt * 0.88;
        CGFloat midY = pt * 0.50;
        CGFloat rx = pt * 0.76;
        CGFloat lx = pt * 0.24;

        CGContextMoveToPoint(c, lx, pt * 0.30);
        CGContextAddLineToPoint(c, rx, pt * 0.70);
        CGContextAddLineToPoint(c, cx, botY);
        CGContextAddLineToPoint(c, cx, topY);
        CGContextAddLineToPoint(c, rx, pt * 0.30);
        CGContextAddLineToPoint(c, lx, pt * 0.70);
        CGContextStrokePath(c);
        (void)midY;
    }];
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

UIImage *CC27RenderAirDropGlyph(CGFloat pt) {
    UIImage *priv = CC27PrivateOrPublicSymbol(@"airdrop", pt, UIImageSymbolWeightSemibold);
    if (priv) return priv;

    CGSize sz = CGSizeMake(pt, pt);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    UIImage *img = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGContextSetStrokeColorWithColor(c, UIColor.whiteColor.CGColor);
        CGContextSetFillColorWithColor(c, UIColor.whiteColor.CGColor);
        CGContextSetLineWidth(c, MAX(pt * 0.085, 1.6));
        CGContextSetLineCap(c, kCGLineCapRound);

        CGPoint center = CGPointMake(pt * 0.50, pt * 0.56);
        const CGFloat radii[3] = { pt * 0.16, pt * 0.29, pt * 0.42 };
        for (int i = 0; i < 3; ++i) {
            CGContextAddArc(c, center.x, center.y, radii[i], M_PI * 0.72, M_PI * 2.28, 0);
            CGContextStrokePath(c);
        }
        CGFloat dotR = MAX(pt * 0.065, 1.5);
        CGContextFillEllipseInRect(c, CGRectMake(center.x - dotR, center.y - dotR, dotR * 2.0, dotR * 2.0));
    }];
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

UIImage *CC27RenderPowerGlyph(CGFloat pt) {
    UIImage *sym = CC27PrivateOrPublicSymbol(@"power", pt, UIImageSymbolWeightSemibold);
    if (sym) return sym;

    CGSize sz = CGSizeMake(pt, pt);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    UIImage *img = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGContextSetStrokeColorWithColor(c, UIColor.whiteColor.CGColor);
        CGContextSetLineWidth(c, MAX(pt * 0.11, 1.8));
        CGContextSetLineCap(c, kCGLineCapRound);
        CGPoint center = CGPointMake(pt * 0.5, pt * 0.54);
        CGFloat r = pt * 0.34;
        CGContextAddArc(c, center.x, center.y, r, -M_PI_2 + 0.62, M_PI * 1.5 - 0.62, 0);
        CGContextStrokePath(c);
        CGContextMoveToPoint(c, center.x, pt * 0.13);
        CGContextAddLineToPoint(c, center.x, center.y - r * 0.12);
        CGContextStrokePath(c);
    }];
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

UIImage *CC27LoadIconImage(NSString *symbolName,
                           NSString *pdfName,
                           CGFloat pointSize,
                           UIImageSymbolWeight weight) {
    if (pdfName.length) {
        UIImage *pdfImg = CC27RenderPDFNamed(pdfName, pointSize);
        if (pdfImg) return pdfImg;
    }
    if (symbolName.length) {
        if ([symbolName isEqualToString:@"bluetooth"]) return CC27RenderBluetoothGlyph(pointSize);
        if ([symbolName isEqualToString:@"airdrop"]) return CC27RenderAirDropGlyph(pointSize);
        if ([symbolName isEqualToString:@"power"]) return CC27RenderPowerGlyph(pointSize);
        UIImage *sym = CC27PrivateOrPublicSymbol(symbolName, pointSize, weight);
        if (sym) return sym;
    }
    return CC27PrivateOrPublicSymbol(@"square.grid.2x2.fill", pointSize, weight) ?: CC27RenderPowerGlyph(pointSize);
}

UIImage *CC27LoadIconFromModuleBundle(NSBundle *bundle, NSString *moduleIdentifier, CGFloat pointSize) {
    // 1. Check bundled 27.3 official PDFs first for exact visual match
    static NSDictionary<NSString *, NSString *> *sPDFMap = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sPDFMap = @{
            @"com.apple.control-center.AlarmModule":               @"alarm-48.pdf",
            @"com.apple.control-center.CalculatorModule":          @"calculator-48.pdf",
            @"com.apple.control-center.CameraModule":              @"camera-48.pdf",
            @"com.apple.control-center.FeedbackAssistantModule":   @"feedbackAssist-48.pdf",
            @"com.apple.control-center.MagnifierModule":           @"magnifier-48.pdf",
            @"com.apple.control-center.NFCModule":                 @"nfc-48.pdf",
            @"com.apple.control-center.QRCodeModule":              @"QRcode-48.pdf",
            @"com.apple.control-center.stopwatch":                 @"stopwatch-48.pdf",
            @"com.apple.control-center.VoiceMemosModule":          @"voiceMemo-48.pdf",
            @"com.apple.control-center.WalletModule":              @"wallet-48.pdf",
        };
    });
    NSString *pdf = sPDFMap[moduleIdentifier];
    if (pdf.length) {
        UIImage *img = CC27RenderPDFNamed(pdf, pointSize);
        if (img) return img;
    }

    // 2. Try reading SettingsIcon / AppIcon directly from the real module bundle on device
    if (bundle) {
        NSArray<NSString *> *iconCandidates = @[ @"SettingsIcon", @"Icon", @"ModuleIcon", @"Glyph" ];
        for (NSString *name in iconCandidates) {
            UIImage *img = [UIImage imageNamed:name inBundle:bundle compatibleWithTraitCollection:nil];
            if (img) return img;
        }
        NSString *cfIcon = bundle.infoDictionary[@"CFBundleIconName"];
        if ([cfIcon isKindOfClass:NSString.class] && cfIcon.length) {
            UIImage *img = [UIImage imageNamed:cfIcon inBundle:bundle compatibleWithTraitCollection:nil];
            if (img) return img;
        }
        NSString *assocApp = bundle.infoDictionary[@"CCAssociatedBundleIdentifier"];
        if ([assocApp isKindOfClass:NSString.class] && assocApp.length) {
            SEL iconSel = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
            if ([UIImage respondsToSelector:iconSel]) {
                UIImage *appIcon = ((id (*)(id, SEL, id, int, CGFloat))objc_msgSend)(
                    UIImage.class, iconSel, assocApp, 0, UIScreen.mainScreen.scale);
                if (appIcon) return appIcon;
            }
        }
    }
    return nil;
}
