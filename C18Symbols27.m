#import "C18Symbols27.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <dlfcn.h>
#import <math.h>
#import <stdatomic.h>
#import <stdint.h>
#import <string.h>
#if defined(__has_feature)
#if __has_feature(ptrauth_calls)
#import <ptrauth.h>
#endif
#endif

extern void MSHookMessageEx(Class, SEL, IMP, IMP *);

static BOOL gSymbols27Installed = NO;
static _Thread_local BOOL gInSymbols27 = NO;
static NSString *gSym27Dir = nil;
static NSDictionary<NSString *, NSDictionary *> *gSym27Entries = nil;
static NSDictionary<NSString *, NSString *> *gSym27Aliases = nil;
static NSCache<NSString *, UIImage *> *gSym27RawCache = nil;
static NSCache<NSString *, UIImage *> *gSym27ScaledCache = nil;
static NSCache<UIImageConfiguration *, id> *gSym27CfgCache = nil;
static char kC18Sym27MetaKey;
static uintptr_t gCC18TextStart = 0;
static uintptr_t gCC18TextEnd = 0;
static uintptr_t gCC18ModTextStart = 0;
static uintptr_t gCC18ModTextEnd = 0;
static CFTimeInterval gCC18LastRangeScan = 0.0;

// Lock-free 4096-bit (512B L1-resident) pointer bloom filter.
// Gates every global UIImage/UIImageView/UIButton hook in ~2ns with zero spinlocks
// so 99%+ of unrelated SpringBoard images never touch objc_getAssociatedObject.
static _Atomic uint64_t gSym27PtrBloom[64];

@interface C18Sym27Meta : NSObject
@property (nonatomic, copy) NSString *rawName;
@property (nonatomic, copy) NSString *canonical;
@property (nonatomic, copy) NSString *appliedConfigDesc;
@property (nonatomic, strong) UIImageConfiguration *appliedConfig;
@property (nonatomic) BOOL isPrivate;
@property (nonatomic) BOOL bold;
@end

@implementation C18Sym27Meta
@end

@interface C18Sym27ParsedCfg : NSObject
@property (nonatomic, copy) NSString *desc;
@property (nonatomic) CGFloat pointSize;
@property (nonatomic) CGFloat scaleFactor;
@property (nonatomic) int8_t weightHint; // -1 = unspecified, 0 = regular, 1 = bold
@end

@implementation C18Sym27ParsedCfg
@end

static id (*oSysImg)(id, SEL, NSString *);
static id (*oSysImgCfg)(id, SEL, NSString *, UIImageConfiguration *);
static id (*oPrivSysImg)(id, SEL, NSString *);
static id (*oPrivSysImgCfg)(id, SEL, NSString *, UIImageConfiguration *);
static id (*oNamedInBundle)(id, SEL, NSString *, NSBundle *, UITraitCollection *);
static id (*oNamedInBundleCfg)(id, SEL, NSString *, NSBundle *, UIImageConfiguration *);
static id (*oApplySymCfg)(id, SEL, UIImageSymbolConfiguration *);
static id (*oApplyCfg)(id, SEL, UIImageConfiguration *);
static id (*oWithCfg)(id, SEL, UIImageConfiguration *);
static id (*oWithRenderingMode)(id, SEL, UIImageRenderingMode);
static id (*oWithTintColor)(id, SEL, UIColor *);
static id (*oWithTintColorMode)(id, SEL, UIColor *, UIImageRenderingMode);
static id (*oWithAlignInsets)(id, SEL, UIEdgeInsets);
static id (*oWithBaseline)(id, SEL, CGFloat);
static id (*oFlippedRTL)(id, SEL);
static BOOL (*oIsSymbolImage)(id, SEL);
static id (*oSymbolConfig)(id, SEL);
static id (*oImgViewInitWithImage)(id, SEL, UIImage *);
static id (*oImgViewInitWithImageHi)(id, SEL, UIImage *, UIImage *);
static void (*oImgViewSetImage)(id, SEL, UIImage *);
static void (*oImgViewSetPrefCfg)(id, SEL, UIImageSymbolConfiguration *);
static void (*oBtnSetImgForState)(id, SEL, UIImage *, UIControlState);
static void (*oBtnSetPrefCfgForState)(id, SEL, UIImageSymbolConfiguration *, UIControlState);
static void (*oBtnSetConfig)(id, SEL, UIButtonConfiguration *);

// Forward declarations for all static helpers (strict C99 rule)
static void C18Symbols27MarkTagged(const void *ptr);
static BOOL C18Symbols27MaybeTagged(const void *ptr);
static void C18Symbols27RefreshCC18Ranges(void);
static BOOL C18Symbols27AddrInCC18(const void *rawAddr);
static NSString *C18Symbols27ResolveDir(void);
static void C18Symbols27EnsureLoaded(void);
static NSString *C18Symbols27Canonical(NSString *name);
static C18Sym27ParsedCfg *C18Symbols27ParseConfig(UIImageConfiguration *config);
static BOOL C18Symbols27ConfigIsBold(UIImageConfiguration *config);
static UIImage *C18Symbols27RawImage(NSString *filename);
static UIImage *C18Symbols27RenderFitted(UIImage *raw, CGSize targetSize, UIImage *orig);
static void C18Symbols27AttachMeta(UIImage *img, NSString *rawName, NSString *canonical,
                                   BOOL isPrivate, BOOL bold, UIImageConfiguration *cfg, NSString *cfgDesc);
static void C18Symbols27CopyMeta(UIImage *src, UIImage *dst);
static UIImage *C18Symbols27Lookup(NSString *name, UIImageConfiguration *config,
                                   UIImage *orig, BOOL isPrivate);
static UIImage *C18Symbols27ReapplyConfig(UIImage *img, UIImageConfiguration *config);
static id C18HookSysImg(id self, SEL cmd, NSString *name);
static id C18HookSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config);
static id C18HookPrivSysImg(id self, SEL cmd, NSString *name);
static id C18HookPrivSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config);
static id C18HookNamedInBundle(id self, SEL cmd, NSString *name, NSBundle *bundle, UITraitCollection *traits);
static id C18HookNamedInBundleCfg(id self, SEL cmd, NSString *name, NSBundle *bundle, UIImageConfiguration *config);
static id C18HookApplySymCfg(id self, SEL cmd, UIImageSymbolConfiguration *config);
static id C18HookApplyCfg(id self, SEL cmd, UIImageConfiguration *config);
static id C18HookWithCfg(id self, SEL cmd, UIImageConfiguration *config);
static id C18HookWithRenderingMode(id self, SEL cmd, UIImageRenderingMode mode);
static id C18HookWithTintColor(id self, SEL cmd, UIColor *color);
static id C18HookWithTintColorMode(id self, SEL cmd, UIColor *color, UIImageRenderingMode mode);
static id C18HookWithAlignInsets(id self, SEL cmd, UIEdgeInsets insets);
static id C18HookWithBaseline(id self, SEL cmd, CGFloat offset);
static id C18HookFlippedRTL(id self, SEL cmd);
static BOOL C18HookIsSymbolImage(id self, SEL cmd);
static id C18HookSymbolConfig(id self, SEL cmd);
static id C18HookImgViewInitWithImage(id self, SEL cmd, UIImage *image);
static id C18HookImgViewInitWithImageHi(id self, SEL cmd, UIImage *image, UIImage *highlightedImage);
static void C18HookImgViewSetImage(id self, SEL cmd, UIImage *image);
static void C18HookImgViewSetPrefCfg(id self, SEL cmd, UIImageSymbolConfiguration *config);
static void C18HookBtnSetImgForState(id self, SEL cmd, UIImage *image, UIControlState state);
static void C18HookBtnSetPrefCfgForState(id self, SEL cmd, UIImageSymbolConfiguration *config, UIControlState state);
static void C18HookBtnSetConfig(id self, SEL cmd, UIButtonConfiguration *config);

static void C18Symbols27MarkTagged(const void *ptr) {
    if (!ptr) return;
    uintptr_t v = (uintptr_t)ptr >> 4;
    uint32_t h1 = (uint32_t)((v ^ (v >> 13)) & 4095u);
    uint32_t h2 = (uint32_t)((((uint32_t)v * 2654435761u) >> 20) & 4095u);
    atomic_fetch_or_explicit(&gSym27PtrBloom[h1 >> 6], ((uint64_t)1u) << (h1 & 63u), memory_order_release);
    atomic_fetch_or_explicit(&gSym27PtrBloom[h2 >> 6], ((uint64_t)1u) << (h2 & 63u), memory_order_release);
}

static BOOL C18Symbols27MaybeTagged(const void *ptr) {
    if (!ptr) return NO;
    uintptr_t v = (uintptr_t)ptr >> 4;
    uint32_t h1 = (uint32_t)((v ^ (v >> 13)) & 4095u);
    uint64_t w1 = atomic_load_explicit(&gSym27PtrBloom[h1 >> 6], memory_order_acquire);
    if ((w1 & (((uint64_t)1u) << (h1 & 63u))) == 0) return NO;
    uint32_t h2 = (uint32_t)((((uint32_t)v * 2654435761u) >> 20) & 4095u);
    uint64_t w2 = atomic_load_explicit(&gSym27PtrBloom[h2 >> 6], memory_order_acquire);
    return (w2 & (((uint64_t)1u) << (h2 & 63u))) != 0;
}

static void C18Symbols27RefreshCC18Ranges(void) {
    if (gCC18TextStart && gCC18ModTextStart) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (gCC18LastRangeScan > 0.0 && (now - gCC18LastRangeScan) < 2.0) return;
    gCC18LastRangeScan = now;

    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        BOOL isMain = (strstr(name, "ControlCenter18.dylib") != NULL);
        BOOL isMods = (!isMain && strstr(name, "ControlCenter18Modules.dylib") != NULL);
        if (!isMain && !isMods) continue;
        if (isMain && gCC18TextStart) continue;
        if (isMods && gCC18ModTextStart) continue;
        const struct mach_header_64 *hdr = (const struct mach_header_64 *)_dyld_get_image_header(i);
        if (!hdr || hdr->magic != MH_MAGIC_64) continue;
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const uint8_t *cmdPtr = (const uint8_t *)(hdr + 1);
        for (uint32_t c = 0; c < hdr->ncmds; c++) {
            const struct load_command *lc = (const struct load_command *)cmdPtr;
            if (lc->cmd == LC_SEGMENT_64) {
                const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
                if (strcmp(seg->segname, "__TEXT") == 0) {
                    uintptr_t start = (uintptr_t)((intptr_t)seg->vmaddr + slide);
                    uintptr_t end = start + (uintptr_t)seg->vmsize;
                    if (isMain) {
                        gCC18TextStart = start;
                        gCC18TextEnd = end;
                    } else {
                        gCC18ModTextStart = start;
                        gCC18ModTextEnd = end;
                    }
                    break;
                }
            }
            cmdPtr += lc->cmdsize;
        }
    }
}

static BOOL C18Symbols27AddrInCC18(const void *rawAddr) {
    if (!rawAddr) return NO;
    if (!gCC18TextStart || !gCC18ModTextStart) {
        C18Symbols27RefreshCC18Ranges();
    }
#if defined(__has_feature)
#if __has_feature(ptrauth_calls)
    uintptr_t pc = (uintptr_t)ptrauth_strip((void *)rawAddr, ptrauth_key_return_address);
#else
    uintptr_t pc = (uintptr_t)rawAddr;
#endif
#else
    uintptr_t pc = (uintptr_t)rawAddr;
#endif
    if (gCC18TextStart && pc >= gCC18TextStart && pc < gCC18TextEnd) return YES;
    if (gCC18ModTextStart && pc >= gCC18ModTextStart && pc < gCC18ModTextEnd) return YES;
    return NO;
}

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
        gSym27CfgCache = [[NSCache alloc] init];
        gSym27CfgCache.countLimit = 128;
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

// Parse UIImageConfiguration.description ONCE per unique configuration instance and cache it.
static C18Sym27ParsedCfg *C18Symbols27ParseConfig(UIImageConfiguration *config) {
    if (!config) return nil;
    C18Sym27ParsedCfg *cached = [gSym27CfgCache objectForKey:config];
    if (cached) return cached;

    C18Sym27ParsedCfg *parsed = [C18Sym27ParsedCfg new];
    parsed.pointSize = 24.0;
    parsed.scaleFactor = 1.0;
    parsed.weightHint = -1;
    NSString *desc = config.description;
    parsed.desc = desc.length ? desc : @"";

    if (desc.length) {
        if ([desc rangeOfString:@"Semibold" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [desc rangeOfString:@"Bold" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [desc rangeOfString:@"Heavy" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [desc rangeOfString:@"Black" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            parsed.weightHint = 1;
        } else if ([desc rangeOfString:@"Regular" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                   [desc rangeOfString:@"Medium" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                   [desc rangeOfString:@"Light" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                   [desc rangeOfString:@"Thin" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            parsed.weightHint = 0;
        }

        NSRange r = [desc rangeOfString:@"pointSize="];
        if (r.location != NSNotFound) {
            CGFloat v = (CGFloat)[[desc substringFromIndex:NSMaxRange(r)] doubleValue];
            if (isfinite(v) && v >= 8.0 && v <= 96.0) parsed.pointSize = v;
        } else if ([desc rangeOfString:@"Title0" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                   [desc rangeOfString:@"LargeTitle" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            parsed.pointSize = 34.0;
        } else if ([desc rangeOfString:@"Title1" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            parsed.pointSize = 28.0;
        } else if ([desc rangeOfString:@"Title2" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            parsed.pointSize = 22.0;
        } else if ([desc rangeOfString:@"Title3" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            parsed.pointSize = 20.0;
        }

        if ([desc rangeOfString:@"scale=large" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            parsed.scaleFactor = 1.25;
        } else if ([desc rangeOfString:@"scale=small" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            parsed.scaleFactor = 0.80;
        }
    }

    [gSym27CfgCache setObject:parsed forKey:config];
    return parsed;
}

static BOOL C18Symbols27ConfigIsBold(UIImageConfiguration *config) {
    C18Sym27ParsedCfg *parsed = C18Symbols27ParseConfig(config);
    if (parsed && parsed.weightHint >= 0) {
        return parsed.weightHint == 1;
    }
    return UIAccessibilityIsBoldTextEnabled();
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
    // Symbols27 @3x PNGs are rendered with 6px (2pt) safety padding on each edge around tight ink.
    // Fit the actual ink box into targetSize * 0.94 to match native SF Symbol optical size without double-padding shrinkage.
    CGFloat inkW = MAX(src.width - 4.0, src.width * 0.78);
    CGFloat inkH = MAX(src.height - 4.0, src.height * 0.78);
    CGFloat sx = (targetSize.width * 0.94) / inkW;
    CGFloat sy = (targetSize.height * 0.94) / inkH;
    CGFloat sc = (sx < sy) ? sx : sy;
    CGFloat dw = src.width * sc;
    CGFloat dh = src.height * sc;
    CGRect drawRect = CGRectMake((targetSize.width - dw) * 0.5, (targetSize.height - dh) * 0.5, dw, dh);

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.opaque = NO;
    fmt.scale = 3.0;
    if (@available(iOS 12.0, *)) {
        // 8-bit standard range halves GPU texture memory & bandwidth for monochrome template icons.
        fmt.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    }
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
                                   BOOL isPrivate, BOOL bold, UIImageConfiguration *cfg, NSString *cfgDesc) {
    if (!img || !canonical.length) return;
    C18Sym27Meta *meta = [C18Sym27Meta new];
    meta.rawName = rawName ?: canonical;
    meta.canonical = canonical;
    meta.isPrivate = isPrivate;
    meta.bold = bold;
    meta.appliedConfig = cfg;
    meta.appliedConfigDesc = cfgDesc ?: @"";
    objc_setAssociatedObject(img, &kC18Sym27MetaKey, meta, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    C18Symbols27MarkTagged((__bridge const void *)img);
}

static void C18Symbols27CopyMeta(UIImage *src, UIImage *dst) {
    if (!src || !dst || src == dst) return;
    if (!C18Symbols27MaybeTagged((__bridge const void *)src)) return;
    C18Sym27Meta *meta = objc_getAssociatedObject(src, &kC18Sym27MetaKey);
    if (!meta || !meta.canonical.length) return;
    if (!C18Symbols27MaybeTagged((__bridge const void *)dst) || !objc_getAssociatedObject(dst, &kC18Sym27MetaKey)) {
        C18Symbols27AttachMeta(dst, meta.rawName, meta.canonical, meta.isPrivate, meta.bold,
                               meta.appliedConfig, meta.appliedConfigDesc);
    }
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
    C18Sym27ParsedCfg *parsed = C18Symbols27ParseConfig(config);
    BOOL bold = (parsed && parsed.weightHint >= 0) ? (parsed.weightHint == 1) : UIAccessibilityIsBoldTextEnabled();
    NSString *fname = bold ? (entry[@"boldFile"] ?: entry[@"file"]) : entry[@"file"];
    if (![fname isKindOfClass:NSString.class] || !fname.length) return orig;

    CGSize targetSize;
    BOOL hasOrigMetrics = (orig && orig.size.width > 1.0 && orig.size.height > 1.0);
    if (hasOrigMetrics) {
        targetSize = orig.size;
    } else {
        CGFloat pt = (parsed ? parsed.pointSize : 24.0) * (parsed ? parsed.scaleFactor : 1.0);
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

    NSString *cfgKey = parsed ? parsed.desc : @"";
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
        C18Sym27Meta *existing = objc_getAssociatedObject(cached, &kC18Sym27MetaKey);
        if (!existing || (config && !existing.appliedConfig)) {
            C18Symbols27AttachMeta(cached, name, canonical, isPrivate, bold, config, cfgKey);
        }
        return cached;
    }

    UIImage *raw = C18Symbols27RawImage(fname);
    if (!raw) return orig;
    UIImage *fitted = C18Symbols27RenderFitted(raw, targetSize, hasOrigMetrics ? orig : nil);
    if (!fitted) return orig;
    C18Symbols27AttachMeta(fitted, name, canonical, isPrivate, bold, config, cfgKey);
    [gSym27ScaledCache setObject:fitted forKey:cacheKey];
    return fitted;
}

static UIImage *C18Symbols27ReapplyConfig(UIImage *img, UIImageConfiguration *config) {
    if (!img || !config || !C18Symbols27MaybeTagged((__bridge const void *)img)) return nil;
    C18Sym27Meta *meta = objc_getAssociatedObject(img, &kC18Sym27MetaKey);
    if (!meta || !meta.canonical.length) return nil;

    // Fast path: identical configuration pointer already applied.
    if (meta.appliedConfig == config) return nil;

    // Merge previous appliedConfig with incoming config so secondary weight/scale/color configs
    // never erase an earlier pointSize and shrink the glyph back to 17pt.
    UIImageConfiguration *effective = config;
    if (meta.appliedConfig && [meta.appliedConfig respondsToSelector:@selector(configurationByApplyingConfiguration:)]) {
        UIImageConfiguration *merged = [meta.appliedConfig configurationByApplyingConfiguration:config];
        if (merged) effective = merged;
    }

    C18Sym27ParsedCfg *parsed = C18Symbols27ParseConfig(effective);
    NSString *cfgKey = parsed ? parsed.desc : @"";
    if (cfgKey.length && [meta.appliedConfigDesc isEqualToString:cfgKey]) {
        return nil;
    }
    BOOL prev = gInSymbols27;
    gInSymbols27 = YES;
    UIImage *nativeRef = nil;
    if (meta.isPrivate && oPrivSysImgCfg) {
        nativeRef = oPrivSysImgCfg(UIImage.class, sel_registerName("_systemImageNamed:withConfiguration:"), meta.rawName, effective);
    }
    if (!nativeRef && oSysImgCfg) {
        nativeRef = oSysImgCfg(UIImage.class, @selector(systemImageNamed:withConfiguration:), meta.rawName, effective);
    }
    if (!nativeRef && ![meta.rawName isEqualToString:meta.canonical] && oSysImgCfg) {
        nativeRef = oSysImgCfg(UIImage.class, @selector(systemImageNamed:withConfiguration:), meta.canonical, effective);
    }
    UIImage *res = C18Symbols27Lookup(meta.rawName, effective,
                                      [nativeRef isKindOfClass:UIImage.class] ? nativeRef : nil,
                                      meta.isPrivate);
    gInSymbols27 = prev;
    if (res && res != img) {
        C18Symbols27AttachMeta(res, meta.rawName, meta.canonical, meta.isPrivate,
                               C18Symbols27ConfigIsBold(effective), effective, cfgKey);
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

static id C18HookNamedInBundleCfg(id self, SEL cmd, NSString *name, NSBundle *bundle, UIImageConfiguration *config) {
    id orig = oNamedInBundleCfg ? oNamedInBundleCfg(self, cmd, name, bundle, config) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class] || ![bundle isKindOfClass:NSBundle.class]) return orig;
    NSString *bpath = bundle.bundlePath;
    if (!bpath.length || [bpath rangeOfString:@"HearingAidsModule18.bundle"].location == NSNotFound) {
        return orig;
    }
    gInSymbols27 = YES;
    UIImage *res = C18Symbols27Lookup(name, config, [orig isKindOfClass:UIImage.class] ? orig : nil, NO);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C18HookApplySymCfg(id self, SEL cmd, UIImageSymbolConfiguration *config) {
    if (!gInSymbols27 && config && C18Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class]) {
        UIImage *reapplied = C18Symbols27ReapplyConfig((UIImage *)self, config);
        if (reapplied) return reapplied;
    }
    id out = oApplySymCfg ? oApplySymCfg(self, cmd, config) : self;
    if (C18Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C18Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
    }
    return out;
}

static id C18HookApplyCfg(id self, SEL cmd, UIImageConfiguration *config) {
    if (!gInSymbols27 && C18Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [config isKindOfClass:UIImageSymbolConfiguration.class]) {
        UIImage *reapplied = C18Symbols27ReapplyConfig((UIImage *)self, config);
        if (reapplied) return reapplied;
    }
    id out = oApplyCfg ? oApplyCfg(self, cmd, config) : self;
    if (C18Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C18Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
    }
    return out;
}

static id C18HookWithCfg(id self, SEL cmd, UIImageConfiguration *config) {
    if (!gInSymbols27 && C18Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [config isKindOfClass:UIImageSymbolConfiguration.class]) {
        UIImage *reapplied = C18Symbols27ReapplyConfig((UIImage *)self, config);
        if (reapplied) return reapplied;
    }
    id out = oWithCfg ? oWithCfg(self, cmd, config) : self;
    if (C18Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C18Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
    }
    return out;
}

static id C18HookWithRenderingMode(id self, SEL cmd, UIImageRenderingMode mode) {
    id out = oWithRenderingMode ? oWithRenderingMode(self, cmd, mode) : self;
    if (!gInSymbols27 && C18Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C18Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
    }
    return out;
}

static id C18HookWithTintColor(id self, SEL cmd, UIColor *color) {
    id out = oWithTintColor ? oWithTintColor(self, cmd, color) : self;
    if (!gInSymbols27 && C18Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C18Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
    }
    return out;
}

static id C18HookWithTintColorMode(id self, SEL cmd, UIColor *color, UIImageRenderingMode mode) {
    id out = oWithTintColorMode ? oWithTintColorMode(self, cmd, color, mode) : self;
    if (!gInSymbols27 && C18Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C18Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
    }
    return out;
}

static id C18HookWithAlignInsets(id self, SEL cmd, UIEdgeInsets insets) {
    id out = oWithAlignInsets ? oWithAlignInsets(self, cmd, insets) : self;
    if (!gInSymbols27 && C18Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C18Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
    }
    return out;
}

static id C18HookWithBaseline(id self, SEL cmd, CGFloat offset) {
    id out = oWithBaseline ? oWithBaseline(self, cmd, offset) : self;
    if (!gInSymbols27 && C18Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C18Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
    }
    return out;
}

static id C18HookFlippedRTL(id self, SEL cmd) {
    id out = oFlippedRTL ? oFlippedRTL(self, cmd) : self;
    if (!gInSymbols27 && C18Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C18Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
    }
    return out;
}

static BOOL C18HookIsSymbolImage(id self, SEL cmd) {
    BOOL orig = oIsSymbolImage ? oIsSymbolImage(self, cmd) : NO;
    if (orig || gInSymbols27) return orig;
    // Fast-path: check lock-free bloom + 2-compare PC range FIRST (~2ns, zero spinlocks).
    if (!C18Symbols27MaybeTagged((__bridge const void *)self)) return NO;
    if (!C18Symbols27AddrInCC18(__builtin_return_address(0))) return NO;
    return ([self isKindOfClass:UIImage.class] && objc_getAssociatedObject(self, &kC18Sym27MetaKey) != nil);
}

static id C18HookSymbolConfig(id self, SEL cmd) {
    id orig = oSymbolConfig ? oSymbolConfig(self, cmd) : nil;
    if (orig || gInSymbols27) return orig;
    if (!C18Symbols27MaybeTagged((__bridge const void *)self)) return orig;
    if (!C18Symbols27AddrInCC18(__builtin_return_address(0))) return orig;
    if ([self isKindOfClass:UIImage.class]) {
        C18Sym27Meta *meta = objc_getAssociatedObject(self, &kC18Sym27MetaKey);
        if (meta && [meta.appliedConfig isKindOfClass:UIImageSymbolConfiguration.class]) {
            return meta.appliedConfig;
        }
    }
    return orig;
}

static id C18HookImgViewInitWithImage(id self, SEL cmd, UIImage *image) {
    id res = oImgViewInitWithImage ? oImgViewInitWithImage(self, cmd, image) : self;
    if (!gInSymbols27 && res && C18Symbols27MaybeTagged((__bridge const void *)image) && objc_getAssociatedObject(image, &kC18Sym27MetaKey)) {
        UIImageSymbolConfiguration *pref = [(UIImageView *)res preferredSymbolConfiguration];
        if (pref) {
            UIImage *reapplied = C18Symbols27ReapplyConfig(image, pref);
            if (reapplied && oImgViewSetImage) {
                BOOL prev = gInSymbols27;
                gInSymbols27 = YES;
                oImgViewSetImage(res, @selector(setImage:), reapplied);
                gInSymbols27 = prev;
            }
        }
    }
    return res;
}

static id C18HookImgViewInitWithImageHi(id self, SEL cmd, UIImage *image, UIImage *highlightedImage) {
    id res = oImgViewInitWithImageHi ? oImgViewInitWithImageHi(self, cmd, image, highlightedImage) : self;
    if (!gInSymbols27 && res && C18Symbols27MaybeTagged((__bridge const void *)image) && objc_getAssociatedObject(image, &kC18Sym27MetaKey)) {
        UIImageSymbolConfiguration *pref = [(UIImageView *)res preferredSymbolConfiguration];
        if (pref) {
            UIImage *reapplied = C18Symbols27ReapplyConfig(image, pref);
            if (reapplied && oImgViewSetImage) {
                BOOL prev = gInSymbols27;
                gInSymbols27 = YES;
                oImgViewSetImage(res, @selector(setImage:), reapplied);
                gInSymbols27 = prev;
            }
        }
    }
    return res;
}

static void C18HookImgViewSetImage(id self, SEL cmd, UIImage *image) {
    if (!gInSymbols27 && C18Symbols27MaybeTagged((__bridge const void *)image) && objc_getAssociatedObject(image, &kC18Sym27MetaKey)) {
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
        if (C18Symbols27MaybeTagged((__bridge const void *)cur) && objc_getAssociatedObject(cur, &kC18Sym27MetaKey)) {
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
    if (!gInSymbols27 && C18Symbols27MaybeTagged((__bridge const void *)image) && objc_getAssociatedObject(image, &kC18Sym27MetaKey)) {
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
        if (C18Symbols27MaybeTagged((__bridge const void *)cur) && objc_getAssociatedObject(cur, &kC18Sym27MetaKey)) {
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

static void C18HookBtnSetConfig(id self, SEL cmd, UIButtonConfiguration *config) {
    if (!gInSymbols27 && config && [config isKindOfClass:UIButtonConfiguration.class]) {
        UIImage *img = config.image;
        if (C18Symbols27MaybeTagged((__bridge const void *)img)) {
            UIImageSymbolConfiguration *pref = config.preferredSymbolConfigurationForImage;
            if (pref && objc_getAssociatedObject(img, &kC18Sym27MetaKey)) {
                UIImage *reapplied = C18Symbols27ReapplyConfig(img, pref);
                if (reapplied) {
                    UIButtonConfiguration *patched = [config copy];
                    patched.image = reapplied;
                    config = patched;
                }
            }
        }
    }
    if (oBtnSetConfig) oBtnSetConfig(self, cmd, config);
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
    if (res) C18Symbols27AttachMeta(res, name, canonical, NO, bold, nil, @"");
    return res;
}

void C18Symbols27Install(void) {
    if (gSymbols27Installed) return;
    gSymbols27Installed = YES;
    C18Symbols27EnsureLoaded();
    if (!gSym27Entries.count) return;
    C18Symbols27RefreshCC18Ranges();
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
    SEL s5b = @selector(imageNamed:inBundle:withConfiguration:);
    if (class_getClassMethod(UIImage.class, s5b)) {
        MSHookMessageEx(meta, s5b, (IMP)C18HookNamedInBundleCfg, (IMP *)&oNamedInBundleCfg);
    }
    SEL s6 = @selector(imageByApplyingSymbolConfiguration:);
    if (class_getInstanceMethod(UIImage.class, s6)) {
        MSHookMessageEx(UIImage.class, s6, (IMP)C18HookApplySymCfg, (IMP *)&oApplySymCfg);
    }
    SEL s6b = sel_registerName("imageByApplyingConfiguration:");
    if (class_getInstanceMethod(UIImage.class, s6b)) {
        MSHookMessageEx(UIImage.class, s6b, (IMP)C18HookApplyCfg, (IMP *)&oApplyCfg);
    }
    SEL s7 = @selector(imageWithConfiguration:);
    if (class_getInstanceMethod(UIImage.class, s7)) {
        MSHookMessageEx(UIImage.class, s7, (IMP)C18HookWithCfg, (IMP *)&oWithCfg);
    }
    SEL s7a = @selector(imageWithRenderingMode:);
    if (class_getInstanceMethod(UIImage.class, s7a)) {
        MSHookMessageEx(UIImage.class, s7a, (IMP)C18HookWithRenderingMode, (IMP *)&oWithRenderingMode);
    }
    SEL s7b = @selector(imageWithTintColor:);
    if (class_getInstanceMethod(UIImage.class, s7b)) {
        MSHookMessageEx(UIImage.class, s7b, (IMP)C18HookWithTintColor, (IMP *)&oWithTintColor);
    }
    SEL s7c = @selector(imageWithTintColor:renderingMode:);
    if (class_getInstanceMethod(UIImage.class, s7c)) {
        MSHookMessageEx(UIImage.class, s7c, (IMP)C18HookWithTintColorMode, (IMP *)&oWithTintColorMode);
    }
    SEL s7d = @selector(imageWithAlignmentRectInsets:);
    if (class_getInstanceMethod(UIImage.class, s7d)) {
        MSHookMessageEx(UIImage.class, s7d, (IMP)C18HookWithAlignInsets, (IMP *)&oWithAlignInsets);
    }
    SEL s7e = @selector(imageWithBaselineOffsetFromBottom:);
    if (class_getInstanceMethod(UIImage.class, s7e)) {
        MSHookMessageEx(UIImage.class, s7e, (IMP)C18HookWithBaseline, (IMP *)&oWithBaseline);
    }
    SEL s7f = @selector(imageFlippedForRightToLeftLayoutDirection);
    if (class_getInstanceMethod(UIImage.class, s7f)) {
        MSHookMessageEx(UIImage.class, s7f, (IMP)C18HookFlippedRTL, (IMP *)&oFlippedRTL);
    }
    SEL s7g = @selector(isSymbolImage);
    if (class_getInstanceMethod(UIImage.class, s7g)) {
        MSHookMessageEx(UIImage.class, s7g, (IMP)C18HookIsSymbolImage, (IMP *)&oIsSymbolImage);
    }
    SEL s7h = @selector(symbolConfiguration);
    if (class_getInstanceMethod(UIImage.class, s7h)) {
        MSHookMessageEx(UIImage.class, s7h, (IMP)C18HookSymbolConfig, (IMP *)&oSymbolConfig);
    }
    SEL s8a = @selector(initWithImage:);
    if (class_getInstanceMethod(UIImageView.class, s8a)) {
        MSHookMessageEx(UIImageView.class, s8a, (IMP)C18HookImgViewInitWithImage, (IMP *)&oImgViewInitWithImage);
    }
    SEL s8b = @selector(initWithImage:highlightedImage:);
    if (class_getInstanceMethod(UIImageView.class, s8b)) {
        MSHookMessageEx(UIImageView.class, s8b, (IMP)C18HookImgViewInitWithImageHi, (IMP *)&oImgViewInitWithImageHi);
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
    SEL s12 = @selector(setConfiguration:);
    if (class_getInstanceMethod(UIButton.class, s12)) {
        MSHookMessageEx(UIButton.class, s12, (IMP)C18HookBtnSetConfig, (IMP *)&oBtnSetConfig);
    }
}
