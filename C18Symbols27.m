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

static id (*oSysImg)(id, SEL, NSString *);
static id (*oSysImgCfg)(id, SEL, NSString *, UIImageConfiguration *);
static id (*oPrivSysImg)(id, SEL, NSString *);
static id (*oPrivSysImgCfg)(id, SEL, NSString *, UIImageConfiguration *);

// Forward declarations for all static helpers (C99 rule)
static NSString *C18Symbols27ResolveDir(void);
static void C18Symbols27EnsureLoaded(void);
static NSString *C18Symbols27Canonical(NSString *name);
static BOOL C18Symbols27ConfigIsBold(UIImageConfiguration *config);
static CGFloat C18Symbols27ConfigPointSize(UIImageConfiguration *config);
static UIImage *C18Symbols27RawImage(NSString *filename);
static UIImage *C18Symbols27RenderFitted(UIImage *raw, CGSize targetSize, UIImage *orig);
static UIImage *C18Symbols27Lookup(NSString *name, UIImageConfiguration *config, UIImage *orig);
static id C18HookSysImg(id self, SEL cmd, NSString *name);
static id C18HookSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config);
static id C18HookPrivSysImg(id self, SEL cmd, NSString *name);
static id C18HookPrivSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config);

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
        gSym27RawCache.countLimit = 256;
        gSym27ScaledCache = [[NSCache alloc] init];
        gSym27ScaledCache.countLimit = 384;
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

static UIImage *C18Symbols27Lookup(NSString *name, UIImageConfiguration *config, UIImage *orig) {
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
        CGFloat pt = C18Symbols27ConfigPointSize(config);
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

    UIEdgeInsets insets = hasOrigMetrics ? orig.alignmentRectInsets : UIEdgeInsetsZero;
    CGFloat base = (hasOrigMetrics && orig.hasBaseline) ? orig.baselineOffsetFromBottom : -9999.0;
    NSString *cacheKey = [NSString stringWithFormat:@"%@|%d|%d|%d|%d|%d|%d|%d|%d",
                          canonical, bold ? 1 : 0,
                          (int)llround(targetSize.width * 10.0), (int)llround(targetSize.height * 10.0),
                          (int)llround(insets.top * 10.0), (int)llround(insets.left * 10.0),
                          (int)llround(insets.bottom * 10.0), (int)llround(insets.right * 10.0),
                          (int)llround(base * 10.0)];
    UIImage *cached = [gSym27ScaledCache objectForKey:cacheKey];
    if (cached) return cached;

    UIImage *raw = C18Symbols27RawImage(fname);
    if (!raw) return orig;
    UIImage *fitted = C18Symbols27RenderFitted(raw, targetSize, hasOrigMetrics ? orig : nil);
    if (!fitted) return orig;
    [gSym27ScaledCache setObject:fitted forKey:cacheKey];
    return fitted;
}

static id C18HookSysImg(id self, SEL cmd, NSString *name) {
    id orig = oSysImg ? oSysImg(self, cmd, name) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class]) return orig;
    gInSymbols27 = YES;
    UIImage *res = C18Symbols27Lookup(name, nil, [orig isKindOfClass:UIImage.class] ? orig : nil);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C18HookSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config) {
    id orig = oSysImgCfg ? oSysImgCfg(self, cmd, name, config) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class]) return orig;
    gInSymbols27 = YES;
    UIImage *res = C18Symbols27Lookup(name, config, [orig isKindOfClass:UIImage.class] ? orig : nil);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C18HookPrivSysImg(id self, SEL cmd, NSString *name) {
    id orig = oPrivSysImg ? oPrivSysImg(self, cmd, name) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class]) return orig;
    gInSymbols27 = YES;
    UIImage *res = C18Symbols27Lookup(name, nil, [orig isKindOfClass:UIImage.class] ? orig : nil);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C18HookPrivSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config) {
    id orig = oPrivSysImgCfg ? oPrivSysImgCfg(self, cmd, name, config) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class]) return orig;
    gInSymbols27 = YES;
    UIImage *res = C18Symbols27Lookup(name, config, [orig isKindOfClass:UIImage.class] ? orig : nil);
    gInSymbols27 = NO;
    return res ?: orig;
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
    return C18Symbols27RenderFitted(raw, CGSizeMake(src.width * scale, src.height * scale), nil);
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
}
