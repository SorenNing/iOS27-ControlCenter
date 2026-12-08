#import "C18Symbols27.h"
#import <objc/runtime.h>
#import <dlfcn.h>
#import <math.h>
#import <string.h>

extern void MSHookMessageEx(Class, SEL, IMP, IMP *);

static BOOL gSymbols27Installed = NO;
static _Thread_local BOOL gInSymbols27 = NO;
static NSString *gSym27Dir = nil;
static NSDictionary<NSString *, NSDictionary *> *gSym27Entries = nil;
static NSDictionary<NSString *, NSString *> *gSym27Aliases = nil;
static NSCache<NSString *, UIImage *> *gSym27RawCache = nil;
static NSCache<NSString *, UIImage *> *gSym27ScaledCache = nil;
static char kC18Sym27MetaKey;

@interface C18Sym27Meta : NSObject
@property (nonatomic, copy) NSString *rawName;
@property (nonatomic, copy) NSString *canonical;
@property (nonatomic, copy) NSString *appliedConfigDesc;
@property (nonatomic) BOOL isPrivate;
@property (nonatomic) BOOL bold;
@end

@implementation C18Sym27Meta
@end

static id (*oSysImg)(id, SEL, NSString *);
static id (*oSysImgCfg)(id, SEL, NSString *, UIImageConfiguration *);
static id (*oPrivSysImg)(id, SEL, NSString *);
static id (*oPrivSysImgCfg)(id, SEL, NSString *, UIImageConfiguration *);
static id (*oNamedInBundle)(id, SEL, NSString *, NSBundle *, UITraitCollection *);
static id (*oApplySymCfg)(id, SEL, UIImageSymbolConfiguration *);
static id (*oWithCfg)(id, SEL, UIImageConfiguration *);
static void (*oImgViewSetImage)(id, SEL, UIImage *);
static void (*oImgViewSetPrefCfg)(id, SEL, UIImageSymbolConfiguration *);
static void (*oBtnSetImgForState)(id, SEL, UIImage *, UIControlState);
static void (*oBtnSetPrefCfgForState)(id, SEL, UIImageSymbolConfiguration *, UIControlState);

// Forward declarations for all static helpers (C99 rule)
static NSString *C18Symbols27ResolveDir(void);
static void C18Symbols27EnsureLoaded(void);
static NSString *C18Symbols27Canonical(NSString *name);
static BOOL C18Symbols27ConfigIsBold(UIImageConfiguration *config);
static CGFloat C18Symbols27ConfigPointSize(UIImageConfiguration *config);
static CGFloat C18Symbols27ConfigScaleFactor(UIImageConfiguration *config);
static NSString *C18Symbols27ConfigKey(UIImageConfiguration *config);
static UIImage *C18Symbols27RawImage(NSString *filename);
static UIImage *C18Symbols27RenderFitted(UIImage *raw, CGSize targetSize, UIImage *orig);
static void C18Symbols27AttachMeta(UIImage *img, NSString *rawName, NSString *canonical,
                                   BOOL isPrivate, BOOL bold, NSString *cfgDesc);
static UIImage *C18Symbols27Lookup(NSString *name, UIImageConfiguration *config,
                                   UIImage *orig, BOOL isPrivate);
static UIImage *C18Symbols27ReapplyConfig(UIImage *img, UIImageConfiguration *config);
static id C18HookSysImg(id self, SEL cmd, NSString *name);
static id C18HookSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config);
static id C18HookPrivSysImg(id self, SEL cmd, NSString *name);
static id C18HookPrivSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config);
static id C18HookNamedInBundle(id self, SEL cmd, NSString *name, NSBundle *bundle, UITraitCollection *traits);
static id C18HookApplySymCfg(id self, SEL cmd, UIImageSymbolConfiguration *config);
static id C18HookWithCfg(id self, SEL cmd, UIImageConfiguration *config);
static void C18HookImgViewSetImage(id self, SEL cmd, UIImage *image);
static void C18HookImgViewSetPrefCfg(id self, SEL cmd, UIImageSymbolConfiguration *config);
static void C18HookBtnSetImgForState(id self, SEL cmd, UIImage *image, UIControlState state);
static void C18HookBtnSetPrefCfgForState(id self, SEL cmd, UIImageSymbolConfiguration *config, UIControlState state);

static NSString *C18Symbols27ResolveDir(void) {
    Dl_info info;
    if (dladdr((const void *)C18Symbols27Install, &info) && info.dli_fname) {
        NSString *path = @(info.dli_fname);
        for (NSString *marker in @[@"/usr/lib/TweakInject/", @"/Library/MobileSubstrate/DynamicLibraries/"]) {
            NSRange r = [path rangeOfString:marker options:NSBackwardsSearch];
            if (r.location != NSNotFound) {
                NSString *cand = [[path substringToIndex:r.location] stringByAppendingString:@"/Library/Application Support/ControlCenter18/Symbols27"];
                if ([[NSFileManager defaultManager] fileExistsAtPath:[cand stringByAppendingPathComponent:@"index.json"]]) {
                    return cand;
                }
            }
        }
    }
    for (NSString *fallback in @[
        @"/var/jb/Library/Application Support/ControlCenter18/Symbols27",
        @"/Library/Application Support/ControlCenter18/Symbols27"
    ]) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:[fallback stringByAppendingPathComponent:@"index.json"]]) {
            return fallback;
        }
    }
    return nil;
}

static void C18Symbols27EnsureLoaded(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gSym27RawCache = [[NSCache alloc] init];
        gSym27RawCache.countLimit = 512;
        gSym27ScaledCache = [[NSCache alloc] init];
        gSym27ScaledCache.countLimit = 768;
        NSString *dir = C18Symbols27ResolveDir();
        if (!dir.length) return;
        NSData *data = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"index.json"]];
        if (!data.length) return;
        NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![obj isKindOfClass:NSDictionary.class]) return;
        NSDictionary *syms = obj[@"symbols"];
        NSDictionary *aliases = obj[@"aliases"];
        if ([syms isKindOfClass:NSDictionary.class] && syms.count > 0) {
            gSym27Dir = [dir copy];
            gSym27Entries = [syms copy];
            gSym27Aliases = [aliases isKindOfClass:NSDictionary.class] ? [aliases copy] : @{};
        }
    });
}

static NSString *C18Symbols27Canonical(NSString *name) {
    if (!name.length || !gSym27Entries) return nil;
    if (gSym27Entries[name]) return name;
    NSString *mapped = gSym27Aliases[name];
    if (mapped.length && gSym27Entries[mapped]) return mapped;
    return nil;
}

static BOOL C18Symbols27ConfigIsBold(UIImageConfiguration *config) {
    if (config) {
        NSString *desc = config.description;
        if (desc.length) {
            if ([desc rangeOfString:@"Semibold" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [desc rangeOfString:@"Bold" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [desc rangeOfString:@"Heavy" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [desc rangeOfString:@"Black" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                return YES;
            }
            if ([desc rangeOfString:@"Regular" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [desc rangeOfString:@"Medium" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [desc rangeOfString:@"Light" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [desc rangeOfString:@"Thin" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                return NO;
            }
        }
    }
    return UIAccessibilityIsBoldTextEnabled();
}

static CGFloat C18Symbols27ConfigPointSize(UIImageConfiguration *config) {
    if (config) {
        NSString *desc = config.description;
        if (desc.length) {
            NSRange r = [desc rangeOfString:@"pointSize="];
            if (r.location != NSNotFound) {
                CGFloat v = (CGFloat)strtod(desc.UTF8String + NSMaxRange(r), NULL);
                if (isfinite(v) && v >= 8.0 && v <= 96.0) return v;
            }
        }
    }
    return 24.0;
}

static CGFloat C18Symbols27ConfigScaleFactor(UIImageConfiguration *config) {
    if (config) {
        NSString *desc = config.description;
        if (desc.length) {
            if ([desc rangeOfString:@"scale=large" options:NSCaseInsensitiveSearch].location != NSNotFound) return 1.25;
            if ([desc rangeOfString:@"scale=small" options:NSCaseInsensitiveSearch].location != NSNotFound) return 0.80;
        }
    }
    return 1.0;
}

static NSString *C18Symbols27ConfigKey(UIImageConfiguration *config) {
    if (!config) return @"";
    NSString *desc = config.description;
    return desc.length ? desc : @"";
}

static UIImage *C18Symbols27RawImage(NSString *filename) {
    if (!filename.length || !gSym27Dir.length) return nil;
    UIImage *cached = [gSym27RawCache objectForKey:filename];
    if (cached) return cached;
    NSString *full = [gSym27Dir stringByAppendingPathComponent:filename];
    NSData *data = [NSData dataWithContentsOfFile:full];
    if (!data.length) return nil;
    UIImage *img = [UIImage imageWithData:data scale:3.0];
    if (!img) return nil;
    img = [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    [gSym27RawCache setObject:img forKey:filename];
    return img;
}

static UIImage *C18Symbols27RenderFitted(UIImage *raw, CGSize targetSize, UIImage *orig) {
    if (!raw || !isfinite(targetSize.width) || !isfinite(targetSize.height) ||
        targetSize.width <= 1.0 || targetSize.height <= 1.0) {
        return raw;
    }
    CGSize src = raw.size;
    if (src.width <= 0.1 || src.height <= 0.1) return raw;
    CGFloat sx = targetSize.width / src.width;
    CGFloat sy = targetSize.height / src.height;
    CGFloat sc = (sx < sy) ? sx : sy;
    CGFloat dw = src.width * sc;
    CGFloat dh = src.height * sc;
    CGRect drawRect = CGRectMake((targetSize.width - dw) * 0.5, (targetSize.height - dh) * 0.5, dw, dh);

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.opaque = NO;
    fmt.scale = 3.0;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:targetSize format:fmt];
    UIImage *rendered = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        (void)ctx;
        [raw drawInRect:drawRect];
    }];
    if (!rendered) return raw;
    rendered = [rendered imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    if (orig) {
        UIEdgeInsets insets = orig.alignmentRectInsets;
        if (!UIEdgeInsetsEqualToEdgeInsets(insets, UIEdgeInsetsZero)) {
            rendered = [rendered imageWithAlignmentRectInsets:insets];
        }
        if (orig.hasBaseline) {
            rendered = [rendered imageWithBaselineOffsetFromBottom:orig.baselineOffsetFromBottom];
        }
    }
    return rendered;
}

static void C18Symbols27AttachMeta(UIImage *img, NSString *rawName, NSString *canonical,
                                   BOOL isPrivate, BOOL bold, NSString *cfgDesc) {
    if (!img || !canonical.length) return;
    C18Sym27Meta *meta = [C18Sym27Meta new];
    meta.rawName = rawName ?: canonical;
    meta.canonical = canonical;
    meta.isPrivate = isPrivate;
    meta.bold = bold;
    meta.appliedConfigDesc = cfgDesc ?: @"";
    objc_setAssociatedObject(img, &kC18Sym27MetaKey, meta, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static UIImage *C18Symbols27Lookup(NSString *name, UIImageConfiguration *config,
                                   UIImage *orig, BOOL isPrivate) {
    C18Symbols27EnsureLoaded();
    NSString *canonical = C18Symbols27Canonical(name);
    if (!canonical) return orig;
    if (orig && orig.renderingMode == UIImageRenderingModeAlwaysOriginal) {
        return orig;
    }
    NSDictionary *entry = gSym27Entries[canonical];
    BOOL bold = C18Symbols27ConfigIsBold(config);
    NSString *fname = bold ? (entry[@"boldFile"] ?: entry[@"file"]) : entry[@"file"];
    if (![fname isKindOfClass:NSString.class] || !fname.length) return orig;

    CGSize targetSize;
    BOOL hasOrigMetrics = (orig && orig.size.width > 1.0 && orig.size.height > 1.0);
    if (hasOrigMetrics) {
        targetSize = orig.size;
    } else {
        CGFloat pt = C18Symbols27ConfigPointSize(config) * C18Symbols27ConfigScaleFactor(config);
        CGFloat rawW = [entry[@"width"] doubleValue] / 3.0;
        CGFloat rawH = [entry[@"height"] doubleValue] / 3.0;
        if (rawW > 0.1 && rawH > 0.1) {
            CGFloat maxSide = MAX(rawW, rawH);
            CGFloat scale = (pt * 1.15) / maxSide;
            targetSize = CGSizeMake(rawW * scale, rawH * scale);
        } else {
            targetSize = CGSizeMake(pt, pt);
        }
    }

    NSString *cfgKey = C18Symbols27ConfigKey(config);
    UIEdgeInsets insets = hasOrigMetrics ? orig.alignmentRectInsets : UIEdgeInsetsZero;
    CGFloat base = (hasOrigMetrics && orig.hasBaseline) ? orig.baselineOffsetFromBottom : -9999.0;
    NSString *cacheKey = [NSString stringWithFormat:@"%@|%d|%d|%d|%d|%d|%d|%d|%d",
                          canonical, bold ? 1 : 0,
                          (int)llround(targetSize.width * 10.0), (int)llround(targetSize.height * 10.0),
                          (int)llround(insets.top * 10.0), (int)llround(insets.left * 10.0),
                          (int)llround(insets.bottom * 10.0), (int)llround(insets.right * 10.0),
                          (int)llround(base * 10.0)];
    UIImage *cached = [gSym27ScaledCache objectForKey:cacheKey];
    if (cached) {
        if (!objc_getAssociatedObject(cached, &kC18Sym27MetaKey)) {
            C18Symbols27AttachMeta(cached, name, canonical, isPrivate, bold, cfgKey);
        }
        return cached;
    }

    UIImage *raw = C18Symbols27RawImage(fname);
    if (!raw) return orig;
    UIImage *fitted = C18Symbols27RenderFitted(raw, targetSize, hasOrigMetrics ? orig : nil);
    if (!fitted) return orig;
    C18Symbols27AttachMeta(fitted, name, canonical, isPrivate, bold, cfgKey);
    [gSym27ScaledCache setObject:fitted forKey:cacheKey];
    return fitted;
}

static UIImage *C18Symbols27ReapplyConfig(UIImage *img, UIImageConfiguration *config) {
    if (!img || !config) return nil;
    C18Sym27Meta *meta = objc_getAssociatedObject(img, &kC18Sym27MetaKey);
    if (!meta || !meta.canonical.length) return nil;
    NSString *cfgKey = C18Symbols27ConfigKey(config);
    if (cfgKey.length && [meta.appliedConfigDesc isEqualToString:cfgKey]) {
        return nil;
    }
    BOOL prev = gInSymbols27;
    gInSymbols27 = YES;
    UIImage *nativeRef = nil;
    if (meta.isPrivate && oPrivSysImgCfg) {
        nativeRef = oPrivSysImgCfg(UIImage.class, sel_registerName("_systemImageNamed:withConfiguration:"), meta.rawName, config);
    }
    if (!nativeRef && oSysImgCfg) {
        nativeRef = oSysImgCfg(UIImage.class, @selector(systemImageNamed:withConfiguration:), meta.rawName, config);
    }
    if (!nativeRef && ![meta.rawName isEqualToString:meta.canonical] && oSysImgCfg) {
        nativeRef = oSysImgCfg(UIImage.class, @selector(systemImageNamed:withConfiguration:), meta.canonical, config);
    }
    UIImage *res = C18Symbols27Lookup(meta.rawName, config,
                                      [nativeRef isKindOfClass:UIImage.class] ? nativeRef : nil,
                                      meta.isPrivate);
    gInSymbols27 = prev;
    if (res && res != img) {
        C18Symbols27AttachMeta(res, meta.rawName, meta.canonical, meta.isPrivate,
                               C18Symbols27ConfigIsBold(config), cfgKey);
        return res;
    }
    return nil;
}

static id C18HookSysImg(id self, SEL cmd, NSString *name) {
    id orig = oSysImg ? oSysImg(self, cmd, name) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class]) return orig;
    gInSymbols27 = YES;
    UIImage *res = C18Symbols27Lookup(name, nil, [orig isKindOfClass:UIImage.class] ? orig : nil, NO);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C18HookSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config) {
    id orig = oSysImgCfg ? oSysImgCfg(self, cmd, name, config) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class]) return orig;
    gInSymbols27 = YES;
    UIImage *res = C18Symbols27Lookup(name, config, [orig isKindOfClass:UIImage.class] ? orig : nil, NO);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C18HookPrivSysImg(id self, SEL cmd, NSString *name) {
    id orig = oPrivSysImg ? oPrivSysImg(self, cmd, name) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class]) return orig;
    gInSymbols27 = YES;
    UIImage *res = C18Symbols27Lookup(name, nil, [orig isKindOfClass:UIImage.class] ? orig : nil, YES);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C18HookPrivSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config) {
    id orig = oPrivSysImgCfg ? oPrivSysImgCfg(self, cmd, name, config) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class]) return orig;
    gInSymbols27 = YES;
    UIImage *res = C18Symbols27Lookup(name, config, [orig isKindOfClass:UIImage.class] ? orig : nil, YES);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C18HookNamedInBundle(id self, SEL cmd, NSString *name, NSBundle *bundle, UITraitCollection *traits) {
    id orig = oNamedInBundle ? oNamedInBundle(self, cmd, name, bundle, traits) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class] || ![bundle isKindOfClass:NSBundle.class]) return orig;
    NSString *bpath = bundle.bundlePath;
    if (!bpath.length || [bpath rangeOfString:@"HearingAidsModule18.bundle"].location == NSNotFound) {
        return orig;
    }
    gInSymbols27 = YES;
    UIImage *res = C18Symbols27Lookup(name, nil, [orig isKindOfClass:UIImage.class] ? orig : nil, NO);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C18HookApplySymCfg(id self, SEL cmd, UIImageSymbolConfiguration *config) {
    if (!gInSymbols27 && [self isKindOfClass:UIImage.class] && config) {
        UIImage *reapplied = C18Symbols27ReapplyConfig((UIImage *)self, config);
        if (reapplied) return reapplied;
    }
    return oApplySymCfg ? oApplySymCfg(self, cmd, config) : self;
}

static id C18HookWithCfg(id self, SEL cmd, UIImageConfiguration *config) {
    if (!gInSymbols27 && [self isKindOfClass:UIImage.class] && [config isKindOfClass:UIImageSymbolConfiguration.class]) {
        UIImage *reapplied = C18Symbols27ReapplyConfig((UIImage *)self, config);
        if (reapplied) return reapplied;
    }
    return oWithCfg ? oWithCfg(self, cmd, config) : self;
}

static void C18HookImgViewSetImage(id self, SEL cmd, UIImage *image) {
    if (!gInSymbols27 && image && objc_getAssociatedObject(image, &kC18Sym27MetaKey)) {
        UIImageSymbolConfiguration *pref = [(UIImageView *)self preferredSymbolConfiguration];
        if (pref) {
            UIImage *reapplied = C18Symbols27ReapplyConfig(image, pref);
            if (reapplied) image = reapplied;
        }
    }
    if (oImgViewSetImage) oImgViewSetImage(self, cmd, image);
}

static void C18HookImgViewSetPrefCfg(id self, SEL cmd, UIImageSymbolConfiguration *config) {
    if (oImgViewSetPrefCfg) oImgViewSetPrefCfg(self, cmd, config);
    if (!gInSymbols27 && config) {
        UIImage *cur = [(UIImageView *)self image];
        if (cur && objc_getAssociatedObject(cur, &kC18Sym27MetaKey)) {
            UIImage *reapplied = C18Symbols27ReapplyConfig(cur, config);
            if (reapplied && oImgViewSetImage) {
                BOOL prev = gInSymbols27;
                gInSymbols27 = YES;
                oImgViewSetImage(self, @selector(setImage:), reapplied);
                gInSymbols27 = prev;
            }
        }
    }
}

static void C18HookBtnSetImgForState(id self, SEL cmd, UIImage *image, UIControlState state) {
    if (!gInSymbols27 && image && objc_getAssociatedObject(image, &kC18Sym27MetaKey)) {
        UIImageSymbolConfiguration *pref = [(UIButton *)self preferredSymbolConfigurationForImageInState:state];
        if (!pref && state != UIControlStateNormal) {
            pref = [(UIButton *)self preferredSymbolConfigurationForImageInState:UIControlStateNormal];
        }
        if (pref) {
            UIImage *reapplied = C18Symbols27ReapplyConfig(image, pref);
            if (reapplied) image = reapplied;
        }
    }
    if (oBtnSetImgForState) oBtnSetImgForState(self, cmd, image, state);
}

static void C18HookBtnSetPrefCfgForState(id self, SEL cmd, UIImageSymbolConfiguration *config, UIControlState state) {
    if (oBtnSetPrefCfgForState) oBtnSetPrefCfgForState(self, cmd, config, state);
    if (!gInSymbols27 && config) {
        UIImage *cur = [(UIButton *)self imageForState:state];
        if (cur && objc_getAssociatedObject(cur, &kC18Sym27MetaKey)) {
            UIImage *reapplied = C18Symbols27ReapplyConfig(cur, config);
            if (reapplied && oBtnSetImgForState) {
                BOOL prev = gInSymbols27;
                gInSymbols27 = YES;
                oBtnSetImgForState(self, @selector(setImage:forState:), reapplied, state);
                gInSymbols27 = prev;
            }
        }
    }
}

UIImage *C18Symbol27Image(NSString *name, CGFloat pointSize, BOOL bold) {
    if (!name.length) return nil;
    C18Symbols27EnsureLoaded();
    NSString *canonical = C18Symbols27Canonical(name);
    if (!canonical) return nil;
    NSDictionary *entry = gSym27Entries[canonical];
    NSString *fname = bold ? (entry[@"boldFile"] ?: entry[@"file"]) : entry[@"file"];
    UIImage *raw = C18Symbols27RawImage(fname);
    if (!raw) return nil;
    CGFloat pt = (isfinite(pointSize) && pointSize > 1.0) ? pointSize : 24.0;
    CGSize src = raw.size;
    CGFloat maxSide = MAX(src.width, src.height);
    if (maxSide <= 0.1) return raw;
    CGFloat scale = pt / maxSide;
    UIImage *res = C18Symbols27RenderFitted(raw, CGSizeMake(src.width * scale, src.height * scale), nil);
    if (res) C18Symbols27AttachMeta(res, name, canonical, NO, bold, @"");
    return res;
}

void C18Symbols27Install(void) {
    if (gSymbols27Installed) return;
    gSymbols27Installed = YES;
    C18Symbols27EnsureLoaded();
    if (!gSym27Entries.count) return;
    Class meta = object_getClass((id)UIImage.class);
    if (!meta) return;

    SEL s1 = @selector(systemImageNamed:);
    if (class_getClassMethod(UIImage.class, s1)) {
        MSHookMessageEx(meta, s1, (IMP)C18HookSysImg, (IMP *)&oSysImg);
    }
    SEL s2 = @selector(systemImageNamed:withConfiguration:);
    if (class_getClassMethod(UIImage.class, s2)) {
        MSHookMessageEx(meta, s2, (IMP)C18HookSysImgCfg, (IMP *)&oSysImgCfg);
    }
    SEL s3 = sel_registerName("_systemImageNamed:");
    if (class_getClassMethod(UIImage.class, s3)) {
        MSHookMessageEx(meta, s3, (IMP)C18HookPrivSysImg, (IMP *)&oPrivSysImg);
    }
    SEL s4 = sel_registerName("_systemImageNamed:withConfiguration:");
    if (class_getClassMethod(UIImage.class, s4)) {
        MSHookMessageEx(meta, s4, (IMP)C18HookPrivSysImgCfg, (IMP *)&oPrivSysImgCfg);
    }
    SEL s5 = @selector(imageNamed:inBundle:compatibleWithTraitCollection:);
    if (class_getClassMethod(UIImage.class, s5)) {
        MSHookMessageEx(meta, s5, (IMP)C18HookNamedInBundle, (IMP *)&oNamedInBundle);
    }
    SEL s6 = @selector(imageByApplyingSymbolConfiguration:);
    if (class_getInstanceMethod(UIImage.class, s6)) {
        MSHookMessageEx(UIImage.class, s6, (IMP)C18HookApplySymCfg, (IMP *)&oApplySymCfg);
    }
    SEL s7 = @selector(imageWithConfiguration:);
    if (class_getInstanceMethod(UIImage.class, s7)) {
        MSHookMessageEx(UIImage.class, s7, (IMP)C18HookWithCfg, (IMP *)&oWithCfg);
    }
    SEL s8 = @selector(setImage:);
    if (class_getInstanceMethod(UIImageView.class, s8)) {
        MSHookMessageEx(UIImageView.class, s8, (IMP)C18HookImgViewSetImage, (IMP *)&oImgViewSetImage);
    }
    SEL s9 = @selector(setPreferredSymbolConfiguration:);
    if (class_getInstanceMethod(UIImageView.class, s9)) {
        MSHookMessageEx(UIImageView.class, s9, (IMP)C18HookImgViewSetPrefCfg, (IMP *)&oImgViewSetPrefCfg);
    }
    SEL s10 = @selector(setImage:forState:);
    if (class_getInstanceMethod(UIButton.class, s10)) {
        MSHookMessageEx(UIButton.class, s10, (IMP)C18HookBtnSetImgForState, (IMP *)&oBtnSetImgForState);
    }
    SEL s11 = @selector(setPreferredSymbolConfiguration:forImageInState:);
    if (class_getInstanceMethod(UIButton.class, s11)) {
        MSHookMessageEx(UIButton.class, s11, (IMP)C18HookBtnSetPrefCfgForState, (IMP *)&oBtnSetPrefCfgForState);
    }
}
