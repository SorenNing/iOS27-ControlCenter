#import "C27Symbols27.h"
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
static BOOL gBtnGlyphGuardInstalled = NO;
static _Thread_local BOOL gInSymbols27 = NO;
static NSString *gSym27Dir = nil;
static NSData *gSym27AlphaPack = nil;
static NSUInteger gSym27PackBits = 8;
static NSDictionary<NSString *, NSDictionary *> *gSym27Entries = nil;
static NSDictionary<NSString *, NSString *> *gSym27Aliases = nil;
static NSCache<NSString *, UIImage *> *gSym27RawCache = nil;
static NSCache<NSString *, UIImage *> *gSym27ScaledCache = nil;
static NSCache<UIImageConfiguration *, id> *gSym27CfgCache = nil;
static char kC27Sym27MetaKey;
static _Atomic uintptr_t gCC27TextStart = 0;
static _Atomic uintptr_t gCC27TextEnd = 0;
static _Atomic uintptr_t gCC27ModTextStart = 0;
static _Atomic uintptr_t gCC27ModTextEnd = 0;
static _Atomic int gCC27NeedRescan = 1;
static _Atomic uint32_t gCC27ScannedImageCount = 0;
static _Atomic int gSym27BoldTextCache = -1;
static CFTimeInterval gCC27LastRangeScan = 0.0;

static BOOL C27Symbols27IsBoldTextEnabled(void);
static BOOL C27Symbols27IsBoldTextEnabled(void) {
    int v = atomic_load_explicit(&gSym27BoldTextCache, memory_order_acquire);
    if (v >= 0) return v != 0;
    BOOL bold = UIAccessibilityIsBoldTextEnabled();
    atomic_store_explicit(&gSym27BoldTextCache, bold ? 1 : 0, memory_order_release);
    return bold;
}

// Lock-free 4096-slot exact-pointer 2-way table (32KiB L1/L2-resident).
// Unlike a monotonic bloom filter, exact pointer slots never saturate into
// false positives over long uptime; unrelated SpringBoard images exit in ~1ns.
// Cache hits always re-mark their pointer, and ControlCenter27 callers check
// AddrInCC27 directly so CC glyph sizing can never suffer an eviction miss.
static _Atomic uintptr_t gSym27PtrTable[4096];
static NSBundle *gSym27HearingBundle = nil;

@interface C27Sym27Meta : NSObject
@property (nonatomic, copy) NSString *rawName;
@property (nonatomic, copy) NSString *canonical;
@property (nonatomic, copy) NSString *appliedConfigDesc;
@property (nonatomic, strong) UIImageConfiguration *appliedConfig;
@property (nonatomic, strong) UIColor *tintColor;
@property (nonatomic) UIImageRenderingMode explicitRenderingMode;
@property (nonatomic) BOOL usedDefaultUnconfiguredMetrics;
@property (nonatomic) BOOL isPrivate;
@property (nonatomic) BOOL bold;
@end

@implementation C27Sym27Meta
@end

@interface C27Sym27ParsedCfg : NSObject
@property (nonatomic, copy) NSString *desc;
@property (nonatomic) CGFloat pointSize;
@property (nonatomic) CGFloat scaleFactor;
@property (nonatomic) int8_t weightHint; // -1 = unspecified, 0 = regular, 1 = bold
@end

@implementation C27Sym27ParsedCfg
@end

static id (*oSysImg)(id, SEL, NSString *);
static id (*oSysImgCfg)(id, SEL, NSString *, UIImageConfiguration *);
static id (*oPrivSysImg)(id, SEL, NSString *);
static id (*oPrivSysImgCfg)(id, SEL, NSString *, UIImageConfiguration *);
static id (*oNamedInBundle)(id, SEL, NSString *, NSBundle *, UITraitCollection *);
static id (*oApplySymCfg)(id, SEL, UIImageSymbolConfiguration *);
static id (*oApplyCfg)(id, SEL, UIImageConfiguration *);
static id (*oWithCfg)(id, SEL, UIImageConfiguration *);
static id (*oWithRenderingMode)(id, SEL, UIImageRenderingMode);
static id (*oWithTintColor)(id, SEL, UIColor *);
static id (*oWithTintColorMode)(id, SEL, UIColor *, UIImageRenderingMode);
static BOOL (*oIsSymbolImage)(id, SEL);
static id (*oSymbolConfig)(id, SEL);
static id (*oImgViewInitWithImage)(id, SEL, UIImage *);
static void (*oImgViewSetImage)(id, SEL, UIImage *);
static void (*oImgViewSetPrefCfg)(id, SEL, UIImageSymbolConfiguration *);
static void (*oBtnSetImgForState)(id, SEL, UIImage *, UIControlState);
static void (*oBtnSetPrefCfgForState)(id, SEL, UIImageSymbolConfiguration *, UIControlState);
static void (*oBtnSetConfig)(id, SEL, UIButtonConfiguration *);
static void (*oBtnModSetGlyphImage)(id, SEL, UIImage *);

// Forward declarations for all static helpers (strict C99 rule)
static void C27Symbols27MarkTagged(const void *ptr);
static BOOL C27Symbols27MaybeTagged(const void *ptr);
static void C27Symbols27OnImageAdd(const struct mach_header *mh, intptr_t slide);
static void C27Symbols27RefreshCC27Ranges(void);
static BOOL C27Symbols27AddrInCC27(const void *rawAddr);
static NSString *C27Symbols27ResolveDir(void);
static void C27Symbols27EnsureLoaded(void);
static NSString *C27Symbols27Canonical(NSString *name);
static C27Sym27ParsedCfg *C27Symbols27ParseConfig(UIImageConfiguration *config);
static BOOL C27Symbols27ConfigIsBold(UIImageConfiguration *config);
static UIImage *C27Symbols27RawImage(NSString *canonical, NSDictionary *entry, BOOL bold);
static UIImage *C27Symbols27RenderFitted(UIImage *raw, CGSize targetSize, UIImage *orig);
static C27Sym27Meta *C27Symbols27AttachMeta(UIImage *img, NSString *rawName, NSString *canonical,
                                           BOOL isPrivate, BOOL bold, UIImageConfiguration *cfg, NSString *cfgDesc);
static C27Sym27Meta *C27Symbols27CopyMeta(UIImage *src, UIImage *dst);
static UIImage *C27Symbols27Lookup(NSString *name, UIImageConfiguration *config,
                                   UIImage *orig, BOOL isPrivate);
static UIImage *C27Symbols27ReapplyConfig(UIImage *img, UIImageConfiguration *config);
static id C27HookSysImg(id self, SEL cmd, NSString *name);
static id C27HookSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config);
static id C27HookPrivSysImg(id self, SEL cmd, NSString *name);
static id C27HookPrivSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config);
static id C27HookNamedInBundle(id self, SEL cmd, NSString *name, NSBundle *bundle, UITraitCollection *traits);
static id C27HookApplySymCfg(id self, SEL cmd, UIImageSymbolConfiguration *config);
static id C27HookApplyCfg(id self, SEL cmd, UIImageConfiguration *config);
static id C27HookWithCfg(id self, SEL cmd, UIImageConfiguration *config);
static id C27HookWithRenderingMode(id self, SEL cmd, UIImageRenderingMode mode);
static id C27HookWithTintColor(id self, SEL cmd, UIColor *color);
static id C27HookWithTintColorMode(id self, SEL cmd, UIColor *color, UIImageRenderingMode mode);
static BOOL C27HookIsSymbolImage(id self, SEL cmd);
static id C27HookSymbolConfig(id self, SEL cmd);
static id C27HookImgViewInitWithImage(id self, SEL cmd, UIImage *image);
static void C27HookImgViewSetImage(id self, SEL cmd, UIImage *image);
static void C27HookImgViewSetPrefCfg(id self, SEL cmd, UIImageSymbolConfiguration *config);
static void C27HookBtnSetImgForState(id self, SEL cmd, UIImage *image, UIControlState state);
static void C27HookBtnSetPrefCfgForState(id self, SEL cmd, UIImageSymbolConfiguration *config, UIControlState state);
static void C27HookBtnSetConfig(id self, SEL cmd, UIButtonConfiguration *config);
static void C27HookBtnModSetGlyphImage(id self, SEL cmd, UIImage *image);

static void C27Symbols27MarkTagged(const void *ptr) {
    if (!ptr) return;
    uintptr_t p = (uintptr_t)ptr;
    uintptr_t v = p >> 4;
    uint32_t s1 = (uint32_t)((v ^ (v >> 12)) & 4095u);
    uint32_t s2 = (uint32_t)((((uint32_t)v * 2654435761u) >> 20) & 4095u);
    uintptr_t cur1 = atomic_load_explicit(&gSym27PtrTable[s1], memory_order_relaxed);
    if (cur1 == p) return;
    if (cur1 == 0) {
        atomic_store_explicit(&gSym27PtrTable[s1], p, memory_order_release);
        return;
    }
    atomic_store_explicit(&gSym27PtrTable[s2], p, memory_order_release);
}

static BOOL C27Symbols27MaybeTagged(const void *ptr) {
    if (!ptr) return NO;
    uintptr_t p = (uintptr_t)ptr;
    uintptr_t v = p >> 4;
    uint32_t s1 = (uint32_t)((v ^ (v >> 12)) & 4095u);
    if (atomic_load_explicit(&gSym27PtrTable[s1], memory_order_acquire) == p) return YES;
    uint32_t s2 = (uint32_t)((((uint32_t)v * 2654435761u) >> 20) & 4095u);
    return atomic_load_explicit(&gSym27PtrTable[s2], memory_order_acquire) == p;
}

static void C27Symbols27OnImageAdd(const struct mach_header *mh, intptr_t slide) {
    (void)mh;
    (void)slide;
    atomic_store_explicit(&gCC27NeedRescan, 1, memory_order_release);
}

static void C27Symbols27RefreshCC27Ranges(void) {
    uintptr_t mainStart = atomic_load_explicit(&gCC27TextStart, memory_order_acquire);
    uintptr_t modsStart = atomic_load_explicit(&gCC27ModTextStart, memory_order_acquire);
    if (mainStart && modsStart) return;
    int need = atomic_exchange_explicit(&gCC27NeedRescan, 0, memory_order_acq_rel);
    if (!need) {
        // Only throttle when main ControlCenter27.dylib is already resolved or no new image loaded.
        CFTimeInterval now = CACurrentMediaTime();
        if (gCC27LastRangeScan > 0.0 && (now - gCC27LastRangeScan) < 2.0) return;
        gCC27LastRangeScan = now;
    } else {
        gCC27LastRangeScan = CACurrentMediaTime();
    }

    uint32_t count = _dyld_image_count();
    uint32_t prevCount = atomic_load_explicit(&gCC27ScannedImageCount, memory_order_acquire);
    uint32_t startIdx = (prevCount <= count) ? prevCount : 0;
    for (uint32_t i = startIdx; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        BOOL isMain = (strstr(name, "ControlCenter27.dylib") != NULL);
        BOOL isMods = (!isMain && strstr(name, "ControlCenter27Modules.dylib") != NULL);
        if (!isMain && !isMods) continue;
        if (isMain && mainStart) continue;
        if (isMods && modsStart) continue;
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
                        atomic_store_explicit(&gCC27TextEnd, end, memory_order_release);
                        atomic_store_explicit(&gCC27TextStart, start, memory_order_release);
                        mainStart = start;
                    } else {
                        atomic_store_explicit(&gCC27ModTextEnd, end, memory_order_release);
                        atomic_store_explicit(&gCC27ModTextStart, start, memory_order_release);
                        modsStart = start;
                    }
                    break;
                }
            }
            cmdPtr += lc->cmdsize;
        }
    }
    atomic_store_explicit(&gCC27ScannedImageCount, count, memory_order_release);
}

static BOOL C27Symbols27AddrInCC27(const void *rawAddr) {
    if (!rawAddr) return NO;
    uintptr_t mainStart = atomic_load_explicit(&gCC27TextStart, memory_order_acquire);
    uintptr_t modsStart = atomic_load_explicit(&gCC27ModTextStart, memory_order_acquire);
    if (!mainStart || (!modsStart && atomic_load_explicit(&gCC27NeedRescan, memory_order_acquire))) {
        C27Symbols27RefreshCC27Ranges();
        mainStart = atomic_load_explicit(&gCC27TextStart, memory_order_acquire);
        modsStart = atomic_load_explicit(&gCC27ModTextStart, memory_order_acquire);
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
    if (mainStart && pc >= mainStart && pc < atomic_load_explicit(&gCC27TextEnd, memory_order_acquire)) return YES;
    if (modsStart && pc >= modsStart && pc < atomic_load_explicit(&gCC27ModTextEnd, memory_order_acquire)) return YES;
    return NO;
}

static NSString *C27Symbols27ResolveDir(void) {
    Dl_info info;
    if (dladdr((const void *)C27Symbols27Install, &info) && info.dli_fname) {
        NSString *path = @(info.dli_fname);
        for (NSString *marker in @[@"/usr/lib/TweakInject/", @"/Library/MobileSubstrate/DynamicLibraries/"]) {
            NSRange r = [path rangeOfString:marker options:NSBackwardsSearch];
            if (r.location != NSNotFound) {
                NSString *cand = [[path substringToIndex:r.location] stringByAppendingString:@"/Library/Application Support/ControlCenter27/Symbols27"];
                if ([[NSFileManager defaultManager] fileExistsAtPath:[cand stringByAppendingPathComponent:@"index.json"]]) {
                    return cand;
                }
            }
        }
    }
    for (NSString *fallback in @[
        @"/var/jb/Library/Application Support/ControlCenter27/Symbols27",
        @"/Library/Application Support/ControlCenter27/Symbols27"
    ]) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:[fallback stringByAppendingPathComponent:@"index.json"]]) {
            return fallback;
        }
    }
    return nil;
}

static void C27Symbols27EnsureLoaded(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gSym27RawCache = [[NSCache alloc] init];
        gSym27RawCache.countLimit = 128;
        gSym27ScaledCache = [[NSCache alloc] init];
        gSym27ScaledCache.countLimit = 192;
        gSym27ScaledCache.totalCostLimit = 6 * 1024 * 1024;
        gSym27CfgCache = [[NSCache alloc] init];
        gSym27CfgCache.countLimit = 64;
        NSString *dir = C27Symbols27ResolveDir();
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
            NSString *packName = obj[@"pack"];
            if ([packName isKindOfClass:NSString.class] && packName.length) {
                NSString *packPath = [dir stringByAppendingPathComponent:packName];
                gSym27AlphaPack = [NSData dataWithContentsOfFile:packPath
                                                         options:NSDataReadingMappedIfSafe
                                                           error:nil];
                NSNumber *bitsObj = obj[@"bits"];
                gSym27PackBits = ([bitsObj isKindOfClass:NSNumber.class] && bitsObj.unsignedIntegerValue == 4) ? 4 : 8;
            }
        }
    });
}

static NSString *C27Symbols27Canonical(NSString *name) {
    if (!name.length || !gSym27Entries) return nil;
    if (gSym27Entries[name]) return name;
    NSString *mapped = gSym27Aliases[name];
    if (mapped.length && gSym27Entries[mapped]) return mapped;
    return nil;
}

// Parse UIImageConfiguration.description ONCE per unique configuration instance and cache it.
static C27Sym27ParsedCfg *C27Symbols27ParseConfig(UIImageConfiguration *config) {
    if (!config) return nil;
    C27Sym27ParsedCfg *cached = [gSym27CfgCache objectForKey:config];
    if (cached) return cached;

    C27Sym27ParsedCfg *parsed = [C27Sym27ParsedCfg new];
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

static BOOL C27Symbols27ConfigIsBold(UIImageConfiguration *config) {
    C27Sym27ParsedCfg *parsed = C27Symbols27ParseConfig(config);
    if (parsed && parsed.weightHint >= 0) {
        return parsed.weightHint == 1;
    }
    return C27Symbols27IsBoldTextEnabled();
}

static UIImage *C27Symbols27RawImage(NSString *canonical, NSDictionary *entry, BOOL bold) {
    if (!canonical.length || ![entry isKindOfClass:NSDictionary.class] || !gSym27Dir.length) return nil;
    NSString *key = bold ? [canonical stringByAppendingString:@"#B"] : [canonical stringByAppendingString:@"#R"];
    UIImage *cached = [gSym27RawCache objectForKey:key];
    if (cached) return cached;

    UIImage *img = nil;
    NSArray *rec = bold ? (entry[@"bold"] ?: entry[@"reg"]) : entry[@"reg"];
    if (gSym27AlphaPack.length && [rec isKindOfClass:NSArray.class] && rec.count == 3) {
        NSUInteger off = [rec[0] unsignedIntegerValue];
        NSUInteger w = [rec[1] unsignedIntegerValue];
        NSUInteger h = [rec[2] unsignedIntegerValue];
        NSUInteger npix = (w <= 1024 && h <= 1024) ? (w * h) : 0;
        NSUInteger needBytes = (gSym27PackBits == 4) ? ((npix + 1) / 2) : npix;
        if (npix > 0 && off <= gSym27AlphaPack.length && needBytes <= gSym27AlphaPack.length - off) {
            const uint8_t *alpha = (const uint8_t *)gSym27AlphaPack.bytes + off;
            uint8_t *rgba = (uint8_t *)malloc(npix * 4);
            if (rgba) {
                if (gSym27PackBits == 4) {
                    for (NSUInteger i = 0; i < npix; i++) {
                        uint8_t b = alpha[i >> 1];
                        uint8_t n = (i & 1) ? (b & 0x0Fu) : (uint8_t)(b >> 4);
                        uint8_t a = (uint8_t)((n << 4) | n);
                        rgba[i * 4 + 0] = a;
                        rgba[i * 4 + 1] = a;
                        rgba[i * 4 + 2] = a;
                        rgba[i * 4 + 3] = a;
                    }
                } else {
                    for (NSUInteger i = 0; i < npix; i++) {
                        uint8_t a = alpha[i];
                        rgba[i * 4 + 0] = a;
                        rgba[i * 4 + 1] = a;
                        rgba[i * 4 + 2] = a;
                        rgba[i * 4 + 3] = a;
                    }
                }
                static CGColorSpaceRef sharedCS = NULL;
                static dispatch_once_t csOnce;
                dispatch_once(&csOnce, ^{ sharedCS = CGColorSpaceCreateDeviceRGB(); });
                CGContextRef ctx = CGBitmapContextCreate(rgba, w, h, 8, w * 4, sharedCS,
                                                         kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
                if (ctx) {
                    CGImageRef cgImg = CGBitmapContextCreateImage(ctx);
                    CGContextRelease(ctx);
                    if (cgImg) {
                        img = [UIImage imageWithCGImage:cgImg scale:3.0 orientation:UIImageOrientationUp];
                        CGImageRelease(cgImg);
                    }
                }
                free(rgba);
            }
        }
    }

    if (!img) {
        NSString *fname = bold ? (entry[@"boldFile"] ?: entry[@"file"]) : entry[@"file"];
        if ([fname isKindOfClass:NSString.class] && fname.length) {
            NSString *full = [gSym27Dir stringByAppendingPathComponent:fname];
            NSData *data = [NSData dataWithContentsOfFile:full];
            if (data.length) img = [UIImage imageWithData:data scale:3.0];
        }
    }
    if (!img) return nil;
    img = [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    [gSym27RawCache setObject:img forKey:key];
    return img;
}

static UIImage *C27Symbols27RenderFitted(UIImage *raw, CGSize targetSize, UIImage *orig) {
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

    static UIGraphicsImageRendererFormat *sharedFmt = nil;
    static dispatch_once_t fmtOnce;
    dispatch_once(&fmtOnce, ^{
        sharedFmt = [UIGraphicsImageRendererFormat preferredFormat];
        sharedFmt.opaque = NO;
        sharedFmt.scale = 3.0;
        if (@available(iOS 12.0, *)) {
            // 8-bit standard range halves GPU texture memory & bandwidth for monochrome template icons.
            sharedFmt.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
        }
    });
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:targetSize format:sharedFmt];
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

static C27Sym27Meta *C27Symbols27AttachMeta(UIImage *img, NSString *rawName, NSString *canonical,
                                           BOOL isPrivate, BOOL bold, UIImageConfiguration *cfg, NSString *cfgDesc) {
    if (!img || !canonical.length) return nil;
    C27Sym27Meta *meta = [C27Sym27Meta new];
    meta.rawName = rawName ?: canonical;
    meta.canonical = canonical;
    meta.isPrivate = isPrivate;
    meta.bold = bold;
    meta.appliedConfig = cfg;
    meta.appliedConfigDesc = cfgDesc ?: @"";
    meta.explicitRenderingMode = UIImageRenderingModeAutomatic;
    objc_setAssociatedObject(img, &kC27Sym27MetaKey, meta, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    C27Symbols27MarkTagged((__bridge const void *)img);
    return meta;
}

static C27Sym27Meta *C27Symbols27CopyMeta(UIImage *src, UIImage *dst) {
    if (!src || !dst || src == dst) return nil;
    C27Sym27Meta *meta = objc_getAssociatedObject(src, &kC27Sym27MetaKey);
    if (!meta || !meta.canonical.length) return nil;
    C27Sym27Meta *existing = objc_getAssociatedObject(dst, &kC27Sym27MetaKey);
    if (existing) {
        C27Symbols27MarkTagged((__bridge const void *)dst);
        return existing;
    }
    C27Sym27Meta *copy = C27Symbols27AttachMeta(dst, meta.rawName, meta.canonical, meta.isPrivate, meta.bold,
                                                meta.appliedConfig, meta.appliedConfigDesc);
    if (copy) {
        copy.tintColor = meta.tintColor;
        copy.explicitRenderingMode = meta.explicitRenderingMode;
        copy.usedDefaultUnconfiguredMetrics = meta.usedDefaultUnconfiguredMetrics;
    }
    return copy;
}

static UIImage *C27Symbols27Lookup(NSString *name, UIImageConfiguration *config,
                                   UIImage *orig, BOOL isPrivate) {
    C27Symbols27EnsureLoaded();
    NSString *canonical = C27Symbols27Canonical(name);
    if (!canonical) return orig;
    if (orig && orig.renderingMode == UIImageRenderingModeAlwaysOriginal) {
        return orig;
    }
    NSDictionary *entry = gSym27Entries[canonical];
    C27Sym27ParsedCfg *parsed = C27Symbols27ParseConfig(config);
    BOOL bold = (parsed && parsed.weightHint >= 0) ? (parsed.weightHint == 1) : C27Symbols27IsBoldTextEnabled();
    NSArray *rec = bold ? (entry[@"bold"] ?: entry[@"reg"]) : entry[@"reg"];
    BOOL hasPackRec = ([rec isKindOfClass:NSArray.class] && rec.count == 3);
    NSString *fname = bold ? (entry[@"boldFile"] ?: entry[@"file"]) : entry[@"file"];
    if (!hasPackRec && (![fname isKindOfClass:NSString.class] || !fname.length)) return orig;

    CGSize targetSize;
    BOOL hasOrigMetrics = (orig && orig.size.width > 1.0 && orig.size.height > 1.0);
    if (hasOrigMetrics) {
        targetSize = orig.size;
    } else {
        CGFloat pt = (parsed ? parsed.pointSize : 24.0) * (parsed ? parsed.scaleFactor : 1.0);
        CGFloat rawW = (hasPackRec ? [rec[1] doubleValue] : [entry[@"width"] doubleValue]) / 3.0;
        CGFloat rawH = (hasPackRec ? [rec[2] doubleValue] : [entry[@"height"] doubleValue]) / 3.0;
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
    BOOL usedDefault17 = (config == nil && hasOrigMetrics);
    UIImage *cached = [gSym27ScaledCache objectForKey:cacheKey];
    if (cached) {
        C27Sym27Meta *existing = objc_getAssociatedObject(cached, &kC27Sym27MetaKey);
        if (!existing || (config && !existing.appliedConfig)) {
            C27Sym27Meta *attached = C27Symbols27AttachMeta(cached, name, canonical, isPrivate, bold, config, cfgKey);
            if (attached) attached.usedDefaultUnconfiguredMetrics = usedDefault17;
        } else {
            if (!existing.appliedConfig && usedDefault17) {
                existing.usedDefaultUnconfiguredMetrics = YES;
            }
            // Re-mark pointer in lock-free table so long-lived cached glyphs never suffer eviction misses.
            C27Symbols27MarkTagged((__bridge const void *)cached);
        }
        return cached;
    }

    UIImage *raw = C27Symbols27RawImage(canonical, entry, bold);
    if (!raw) return orig;
    UIImage *fitted = C27Symbols27RenderFitted(raw, targetSize, hasOrigMetrics ? orig : nil);
    if (!fitted) return orig;
    C27Sym27Meta *attached = C27Symbols27AttachMeta(fitted, name, canonical, isPrivate, bold, config, cfgKey);
    if (attached) attached.usedDefaultUnconfiguredMetrics = usedDefault17;
    [gSym27ScaledCache setObject:fitted forKey:cacheKey];
    return fitted;
}

static UIImage *C27Symbols27ReapplyConfig(UIImage *img, UIImageConfiguration *config) {
    if (!img || !config) return nil;
    C27Sym27Meta *meta = objc_getAssociatedObject(img, &kC27Sym27MetaKey);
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

    C27Sym27ParsedCfg *parsed = C27Symbols27ParseConfig(effective);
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
    UIImage *res = C27Symbols27Lookup(meta.rawName, effective,
                                      [nativeRef isKindOfClass:UIImage.class] ? nativeRef : nil,
                                      meta.isPrivate);
    if (res && res != img) {
        BOOL nextBold = C27Symbols27ConfigIsBold(effective);
        // Preserve tint color / explicit rendering mode on a derived copy without mutating cached templates.
        if (meta.tintColor) {
            UIImage *tinted = nil;
            if (meta.explicitRenderingMode != UIImageRenderingModeAutomatic && oWithTintColorMode) {
                tinted = oWithTintColorMode(res, @selector(imageWithTintColor:renderingMode:),
                                            meta.tintColor, meta.explicitRenderingMode);
            } else if (oWithTintColor) {
                tinted = oWithTintColor(res, @selector(imageWithTintColor:), meta.tintColor);
            }
            if ([tinted isKindOfClass:UIImage.class] && tinted != res) {
                C27Sym27Meta *tm = C27Symbols27AttachMeta(tinted, meta.rawName, meta.canonical, meta.isPrivate,
                                                          nextBold, effective, cfgKey);
                if (tm) {
                    tm.tintColor = meta.tintColor;
                    tm.explicitRenderingMode = meta.explicitRenderingMode;
                }
                gInSymbols27 = prev;
                return tinted;
            }
        } else if (meta.explicitRenderingMode != UIImageRenderingModeAutomatic &&
                   res.renderingMode != meta.explicitRenderingMode && oWithRenderingMode) {
            UIImage *moded = oWithRenderingMode(res, @selector(imageWithRenderingMode:), meta.explicitRenderingMode);
            if ([moded isKindOfClass:UIImage.class] && moded != res) {
                C27Sym27Meta *mm = C27Symbols27AttachMeta(moded, meta.rawName, meta.canonical, meta.isPrivate,
                                                          nextBold, effective, cfgKey);
                if (mm) mm.explicitRenderingMode = meta.explicitRenderingMode;
                gInSymbols27 = prev;
                return moded;
            }
        }
        C27Symbols27AttachMeta(res, meta.rawName, meta.canonical, meta.isPrivate,
                               nextBold, effective, cfgKey);
        gInSymbols27 = prev;
        return res;
    }
    gInSymbols27 = prev;
    return nil;
}

static id C27HookSysImg(id self, SEL cmd, NSString *name) {
    id orig = oSysImg ? oSysImg(self, cmd, name) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class]) return orig;
    gInSymbols27 = YES;
    UIImage *res = C27Symbols27Lookup(name, nil, [orig isKindOfClass:UIImage.class] ? orig : nil, NO);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C27HookSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config) {
    id orig = oSysImgCfg ? oSysImgCfg(self, cmd, name, config) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class]) return orig;
    gInSymbols27 = YES;
    UIImage *res = C27Symbols27Lookup(name, config, [orig isKindOfClass:UIImage.class] ? orig : nil, NO);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C27HookPrivSysImg(id self, SEL cmd, NSString *name) {
    id orig = oPrivSysImg ? oPrivSysImg(self, cmd, name) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class]) return orig;
    gInSymbols27 = YES;
    UIImage *res = C27Symbols27Lookup(name, nil, [orig isKindOfClass:UIImage.class] ? orig : nil, YES);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C27HookPrivSysImgCfg(id self, SEL cmd, NSString *name, UIImageConfiguration *config) {
    id orig = oPrivSysImgCfg ? oPrivSysImgCfg(self, cmd, name, config) : nil;
    if (gInSymbols27 || ![name isKindOfClass:NSString.class]) return orig;
    gInSymbols27 = YES;
    UIImage *res = C27Symbols27Lookup(name, config, [orig isKindOfClass:UIImage.class] ? orig : nil, YES);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C27HookNamedInBundle(id self, SEL cmd, NSString *name, NSBundle *bundle, UITraitCollection *traits) {
    id orig = oNamedInBundle ? oNamedInBundle(self, cmd, name, bundle, traits) : nil;
    if (gInSymbols27 || !bundle || ![name isKindOfClass:NSString.class]) return orig;
    if (bundle != gSym27HearingBundle) {
        if (gSym27HearingBundle != nil) return orig;
        if (![bundle isKindOfClass:NSBundle.class]) return orig;
        NSString *bpath = bundle.bundlePath;
        if (!bpath.length || [bpath rangeOfString:@"HearingAidsModule27.bundle"].location == NSNotFound) {
            return orig;
        }
        gSym27HearingBundle = bundle;
    }
    gInSymbols27 = YES;
    UIImage *res = C27Symbols27Lookup(name, nil, [orig isKindOfClass:UIImage.class] ? orig : nil, NO);
    gInSymbols27 = NO;
    return res ?: orig;
}

static id C27HookApplySymCfg(id self, SEL cmd, UIImageSymbolConfiguration *config) {
    if (gInSymbols27 || !self || !config) return oApplySymCfg ? oApplySymCfg(self, cmd, config) : self;
    BOOL tagged = C27Symbols27MaybeTagged((__bridge const void *)self) || C27Symbols27AddrInCC27(__builtin_return_address(0));
    if (tagged && [self isKindOfClass:UIImage.class]) {
        UIImage *reapplied = C27Symbols27ReapplyConfig((UIImage *)self, config);
        if (reapplied) return reapplied;
    }
    id out = oApplySymCfg ? oApplySymCfg(self, cmd, config) : self;
    if (tagged && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C27Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
    }
    return out;
}

static id C27HookApplyCfg(id self, SEL cmd, UIImageConfiguration *config) {
    if (gInSymbols27 || !self || !config) return oApplyCfg ? oApplyCfg(self, cmd, config) : self;
    BOOL tagged = C27Symbols27MaybeTagged((__bridge const void *)self) || C27Symbols27AddrInCC27(__builtin_return_address(0));
    if (tagged && [self isKindOfClass:UIImage.class] && [config isKindOfClass:UIImageSymbolConfiguration.class]) {
        UIImage *reapplied = C27Symbols27ReapplyConfig((UIImage *)self, config);
        if (reapplied) return reapplied;
    }
    id out = oApplyCfg ? oApplyCfg(self, cmd, config) : self;
    if (tagged && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C27Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
    }
    return out;
}

static id C27HookWithCfg(id self, SEL cmd, UIImageConfiguration *config) {
    if (gInSymbols27 || !self || !config) return oWithCfg ? oWithCfg(self, cmd, config) : self;
    BOOL tagged = C27Symbols27MaybeTagged((__bridge const void *)self) || C27Symbols27AddrInCC27(__builtin_return_address(0));
    if (tagged && [self isKindOfClass:UIImage.class] && [config isKindOfClass:UIImageSymbolConfiguration.class]) {
        UIImage *reapplied = C27Symbols27ReapplyConfig((UIImage *)self, config);
        if (reapplied) return reapplied;
    }
    id out = oWithCfg ? oWithCfg(self, cmd, config) : self;
    if (tagged && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C27Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
    }
    return out;
}

static id C27HookWithRenderingMode(id self, SEL cmd, UIImageRenderingMode mode) {
    id out = oWithRenderingMode ? oWithRenderingMode(self, cmd, mode) : self;
    if (!gInSymbols27 && C27Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C27Sym27Meta *copied = C27Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
        if (copied) copied.explicitRenderingMode = mode;
    }
    return out;
}

static id C27HookWithTintColor(id self, SEL cmd, UIColor *color) {
    id out = oWithTintColor ? oWithTintColor(self, cmd, color) : self;
    if (!gInSymbols27 && C27Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C27Sym27Meta *copied = C27Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
        if (copied && color) copied.tintColor = color;
    }
    return out;
}

static id C27HookWithTintColorMode(id self, SEL cmd, UIColor *color, UIImageRenderingMode mode) {
    id out = oWithTintColorMode ? oWithTintColorMode(self, cmd, color, mode) : self;
    if (!gInSymbols27 && C27Symbols27MaybeTagged((__bridge const void *)self) && [self isKindOfClass:UIImage.class] && [out isKindOfClass:UIImage.class]) {
        C27Sym27Meta *copied = C27Symbols27CopyMeta((UIImage *)self, (UIImage *)out);
        if (copied) {
            if (color) copied.tintColor = color;
            copied.explicitRenderingMode = mode;
        }
    }
    return out;
}

static BOOL C27HookIsSymbolImage(id self, SEL cmd) {
    BOOL orig = oIsSymbolImage ? oIsSymbolImage(self, cmd) : NO;
    if (orig || gInSymbols27) return orig;
    // Fast-path: 2 integer compares for ControlCenter27 callers (~1ns); unrelated callers exit immediately.
    if (!C27Symbols27AddrInCC27(__builtin_return_address(0))) return NO;
    if (![self isKindOfClass:UIImage.class]) return NO;
    if (objc_getAssociatedObject(self, &kC27Sym27MetaKey) != nil) {
        C27Symbols27MarkTagged((__bridge const void *)self);
        return YES;
    }
    return NO;
}

static id C27HookSymbolConfig(id self, SEL cmd) {
    id orig = oSymbolConfig ? oSymbolConfig(self, cmd) : nil;
    if (orig || gInSymbols27) return orig;
    if (!C27Symbols27AddrInCC27(__builtin_return_address(0))) return orig;
    if ([self isKindOfClass:UIImage.class]) {
        C27Sym27Meta *meta = objc_getAssociatedObject(self, &kC27Sym27MetaKey);
        if (meta && [meta.appliedConfig isKindOfClass:UIImageSymbolConfiguration.class]) {
            C27Symbols27MarkTagged((__bridge const void *)self);
            return meta.appliedConfig;
        }
    }
    return orig;
}

static id C27HookImgViewInitWithImage(id self, SEL cmd, UIImage *image) {
    id res = oImgViewInitWithImage ? oImgViewInitWithImage(self, cmd, image) : self;
    if (!gInSymbols27 && image && res && C27Symbols27MaybeTagged((__bridge const void *)image) && objc_getAssociatedObject(image, &kC27Sym27MetaKey)) {
        UIImageSymbolConfiguration *pref = [(UIImageView *)res preferredSymbolConfiguration];
        if (pref) {
            UIImage *reapplied = C27Symbols27ReapplyConfig(image, pref);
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

static void C27HookImgViewSetImage(id self, SEL cmd, UIImage *image) {
    if (!gInSymbols27 && image && C27Symbols27MaybeTagged((__bridge const void *)image) && objc_getAssociatedObject(image, &kC27Sym27MetaKey)) {
        UIImageSymbolConfiguration *pref = [(UIImageView *)self preferredSymbolConfiguration];
        if (pref) {
            UIImage *reapplied = C27Symbols27ReapplyConfig(image, pref);
            if (reapplied) image = reapplied;
        }
    }
    if (oImgViewSetImage) oImgViewSetImage(self, cmd, image);
}

static void C27HookImgViewSetPrefCfg(id self, SEL cmd, UIImageSymbolConfiguration *config) {
    if (oImgViewSetPrefCfg) oImgViewSetPrefCfg(self, cmd, config);
    if (!gInSymbols27 && config) {
        UIImage *cur = [(UIImageView *)self image];
        if (C27Symbols27MaybeTagged((__bridge const void *)cur) && objc_getAssociatedObject(cur, &kC27Sym27MetaKey)) {
            UIImage *reapplied = C27Symbols27ReapplyConfig(cur, config);
            if (reapplied && oImgViewSetImage) {
                BOOL prev = gInSymbols27;
                gInSymbols27 = YES;
                oImgViewSetImage(self, @selector(setImage:), reapplied);
                gInSymbols27 = prev;
            }
        }
    }
}

static void C27HookBtnSetImgForState(id self, SEL cmd, UIImage *image, UIControlState state) {
    if (!gInSymbols27 && image && C27Symbols27MaybeTagged((__bridge const void *)image) && objc_getAssociatedObject(image, &kC27Sym27MetaKey)) {
        UIImageSymbolConfiguration *pref = [(UIButton *)self preferredSymbolConfigurationForImageInState:state];
        if (!pref && state != UIControlStateNormal) {
            pref = [(UIButton *)self preferredSymbolConfigurationForImageInState:UIControlStateNormal];
        }
        if (pref) {
            UIImage *reapplied = C27Symbols27ReapplyConfig(image, pref);
            if (reapplied) image = reapplied;
        }
    }
    if (oBtnSetImgForState) oBtnSetImgForState(self, cmd, image, state);
}

static void C27HookBtnSetPrefCfgForState(id self, SEL cmd, UIImageSymbolConfiguration *config, UIControlState state) {
    if (oBtnSetPrefCfgForState) oBtnSetPrefCfgForState(self, cmd, config, state);
    if (!gInSymbols27 && config) {
        UIImage *cur = [(UIButton *)self imageForState:state];
        if (C27Symbols27MaybeTagged((__bridge const void *)cur) && objc_getAssociatedObject(cur, &kC27Sym27MetaKey)) {
            UIImage *reapplied = C27Symbols27ReapplyConfig(cur, config);
            if (reapplied && oBtnSetImgForState) {
                BOOL prev = gInSymbols27;
                gInSymbols27 = YES;
                oBtnSetImgForState(self, @selector(setImage:forState:), reapplied, state);
                gInSymbols27 = prev;
            }
        }
    }
}

static void C27HookBtnSetConfig(id self, SEL cmd, UIButtonConfiguration *config) {
    if (!gInSymbols27 && config && [config isKindOfClass:UIButtonConfiguration.class]) {
        UIImage *img = config.image;
        if (C27Symbols27MaybeTagged((__bridge const void *)img)) {
            UIImageSymbolConfiguration *pref = config.preferredSymbolConfigurationForImage;
            if (pref && objc_getAssociatedObject(img, &kC27Sym27MetaKey)) {
                UIImage *reapplied = C27Symbols27ReapplyConfig(img, pref);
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

static void C27HookBtnModSetGlyphImage(id self, SEL cmd, UIImage *image) {
    if (!gInSymbols27 && image && C27Symbols27MaybeTagged((__bridge const void *)image) && [image isKindOfClass:UIImage.class]) {
        C27Sym27Meta *meta = objc_getAssociatedObject(image, &kC27Sym27MetaKey);
        if (meta && !meta.appliedConfig && meta.usedDefaultUnconfiguredMetrics) {
            // Standalone connectivity/hearing modules pass unconfigured systemImageNamed: (17pt)
            // before attachment to C27ButtonModuleView; upgrade once to Control Center's 25pt Semibold Medium.
            static CGFloat cachedScreenW = -1.0;
            static UIImageSymbolConfiguration *cachedCfg = nil;
            CGFloat screenW = UIScreen.mainScreen.bounds.size.width;
            if (!cachedCfg || fabs(screenW - cachedScreenW) > 1.0) {
                cachedScreenW = screenW;
                CGFloat scaleFactor = (screenW >= 420.0) ? 1.04 : ((screenW > 1.0 && screenW < 385.0) ? 0.94 : 1.0);
                cachedCfg = [UIImageSymbolConfiguration configurationWithPointSize:(25.0 * scaleFactor)
                                                                            weight:UIImageSymbolWeightSemibold
                                                                             scale:UIImageSymbolScaleMedium];
            }
            if (cachedCfg) {
                UIImage *sized = C27Symbols27ReapplyConfig(image, cachedCfg);
                if (sized) image = sized;
            }
        }
    }
    if (oBtnModSetGlyphImage) oBtnModSetGlyphImage(self, cmd, image);
}

void C27Symbols27InstallButtonGlyphGuard(void) {
    if (gBtnGlyphGuardInstalled) return;
    Class cls = objc_getClass("CCUIButtonModuleView");
    if (!cls) return;
    SEL s = sel_registerName("setGlyphImage:");
    if (!class_getInstanceMethod(cls, s)) return;
    gBtnGlyphGuardInstalled = YES;
    MSHookMessageEx(cls, s, (IMP)C27HookBtnModSetGlyphImage, (IMP *)&oBtnModSetGlyphImage);
}

UIImage *C27Symbol27Image(NSString *name, CGFloat pointSize, BOOL bold) {
    if (!name.length) return nil;
    C27Symbols27EnsureLoaded();
    NSString *canonical = C27Symbols27Canonical(name);
    if (!canonical) return nil;
    NSDictionary *entry = gSym27Entries[canonical];
    UIImage *raw = C27Symbols27RawImage(canonical, entry, bold);
    if (!raw) return nil;
    CGFloat pt = (isfinite(pointSize) && pointSize > 1.0) ? pointSize : 24.0;
    CGSize src = raw.size;
    CGFloat maxSide = MAX(src.width, src.height);
    if (maxSide <= 0.1) return raw;
    CGFloat scale = pt / maxSide;
    UIImage *res = C27Symbols27RenderFitted(raw, CGSizeMake(src.width * scale, src.height * scale), nil);
    if (res) C27Symbols27AttachMeta(res, name, canonical, NO, bold, nil, @"");
    return res;
}

void C27Symbols27Install(void) {
    if (gSymbols27Installed) return;
    gSymbols27Installed = YES;
    C27Symbols27EnsureLoaded();
    if (!gSym27Entries.count) return;
    _dyld_register_func_for_add_image(C27Symbols27OnImageAdd);
    C27Symbols27RefreshCC27Ranges();
    [NSNotificationCenter.defaultCenter addObserverForName:UIAccessibilityBoldTextStatusDidChangeNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(__unused NSNotification *note) {
        atomic_store_explicit(&gSym27BoldTextCache, UIAccessibilityIsBoldTextEnabled() ? 1 : 0, memory_order_release);
    }];
    C27Symbols27InstallButtonGlyphGuard();
    Class meta = object_getClass((id)UIImage.class);
    if (!meta) return;

    SEL s1 = @selector(systemImageNamed:);
    if (class_getClassMethod(UIImage.class, s1)) {
        MSHookMessageEx(meta, s1, (IMP)C27HookSysImg, (IMP *)&oSysImg);
    }
    SEL s2 = @selector(systemImageNamed:withConfiguration:);
    if (class_getClassMethod(UIImage.class, s2)) {
        MSHookMessageEx(meta, s2, (IMP)C27HookSysImgCfg, (IMP *)&oSysImgCfg);
    }
    SEL s3 = sel_registerName("_systemImageNamed:");
    if (class_getClassMethod(UIImage.class, s3)) {
        MSHookMessageEx(meta, s3, (IMP)C27HookPrivSysImg, (IMP *)&oPrivSysImg);
    }
    SEL s4 = sel_registerName("_systemImageNamed:withConfiguration:");
    if (class_getClassMethod(UIImage.class, s4)) {
        MSHookMessageEx(meta, s4, (IMP)C27HookPrivSysImgCfg, (IMP *)&oPrivSysImgCfg);
    }
    SEL s5 = @selector(imageNamed:inBundle:compatibleWithTraitCollection:);
    if (class_getClassMethod(UIImage.class, s5)) {
        MSHookMessageEx(meta, s5, (IMP)C27HookNamedInBundle, (IMP *)&oNamedInBundle);
    }
    SEL s6 = @selector(imageByApplyingSymbolConfiguration:);
    if (class_getInstanceMethod(UIImage.class, s6)) {
        MSHookMessageEx(UIImage.class, s6, (IMP)C27HookApplySymCfg, (IMP *)&oApplySymCfg);
    }
    SEL s6b = sel_registerName("imageByApplyingConfiguration:");
    if (class_getInstanceMethod(UIImage.class, s6b)) {
        MSHookMessageEx(UIImage.class, s6b, (IMP)C27HookApplyCfg, (IMP *)&oApplyCfg);
    }
    SEL s7 = @selector(imageWithConfiguration:);
    if (class_getInstanceMethod(UIImage.class, s7)) {
        MSHookMessageEx(UIImage.class, s7, (IMP)C27HookWithCfg, (IMP *)&oWithCfg);
    }
    SEL s7a = @selector(imageWithRenderingMode:);
    if (class_getInstanceMethod(UIImage.class, s7a)) {
        MSHookMessageEx(UIImage.class, s7a, (IMP)C27HookWithRenderingMode, (IMP *)&oWithRenderingMode);
    }
    SEL s7b = @selector(imageWithTintColor:);
    if (class_getInstanceMethod(UIImage.class, s7b)) {
        MSHookMessageEx(UIImage.class, s7b, (IMP)C27HookWithTintColor, (IMP *)&oWithTintColor);
    }
    SEL s7c = @selector(imageWithTintColor:renderingMode:);
    if (class_getInstanceMethod(UIImage.class, s7c)) {
        MSHookMessageEx(UIImage.class, s7c, (IMP)C27HookWithTintColorMode, (IMP *)&oWithTintColorMode);
    }
    SEL s7g = @selector(isSymbolImage);
    if (class_getInstanceMethod(UIImage.class, s7g)) {
        MSHookMessageEx(UIImage.class, s7g, (IMP)C27HookIsSymbolImage, (IMP *)&oIsSymbolImage);
    }
    SEL s7h = @selector(symbolConfiguration);
    if (class_getInstanceMethod(UIImage.class, s7h)) {
        MSHookMessageEx(UIImage.class, s7h, (IMP)C27HookSymbolConfig, (IMP *)&oSymbolConfig);
    }
    SEL s8a = @selector(initWithImage:);
    if (class_getInstanceMethod(UIImageView.class, s8a)) {
        MSHookMessageEx(UIImageView.class, s8a, (IMP)C27HookImgViewInitWithImage, (IMP *)&oImgViewInitWithImage);
    }
    SEL s8 = @selector(setImage:);
    if (class_getInstanceMethod(UIImageView.class, s8)) {
        MSHookMessageEx(UIImageView.class, s8, (IMP)C27HookImgViewSetImage, (IMP *)&oImgViewSetImage);
    }
    SEL s9 = @selector(setPreferredSymbolConfiguration:);
    if (class_getInstanceMethod(UIImageView.class, s9)) {
        MSHookMessageEx(UIImageView.class, s9, (IMP)C27HookImgViewSetPrefCfg, (IMP *)&oImgViewSetPrefCfg);
    }
    SEL s10 = @selector(setImage:forState:);
    if (class_getInstanceMethod(UIButton.class, s10)) {
        MSHookMessageEx(UIButton.class, s10, (IMP)C27HookBtnSetImgForState, (IMP *)&oBtnSetImgForState);
    }
    SEL s11 = @selector(setPreferredSymbolConfiguration:forImageInState:);
    if (class_getInstanceMethod(UIButton.class, s11)) {
        MSHookMessageEx(UIButton.class, s11, (IMP)C27HookBtnSetPrefCfgForState, (IMP *)&oBtnSetPrefCfgForState);
    }
    SEL s12 = @selector(setConfiguration:);
    if (class_getInstanceMethod(UIButton.class, s12)) {
        MSHookMessageEx(UIButton.class, s12, (IMP)C27HookBtnSetConfig, (IMP *)&oBtnSetConfig);
    }
}
