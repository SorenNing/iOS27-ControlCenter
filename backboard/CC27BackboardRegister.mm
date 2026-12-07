#import "CC27BackboardRegister.h"
#import "CC27BackboardResolver.h"
#import "CC27BackboardRender.h"
#import <CoreFoundation/CoreFoundation.h>
#import <os/lock.h>
#include <dlfcn.h>
#include <notify.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <math.h>

extern "C" {
void *CC27CoreEdge = nullptr;
__attribute__((naked, noinline, used)) uintptr_t CC27EdgeForward(void) {
#if __has_feature(ptrauth_calls)
    __asm__ volatile(
        "adrp x16, _CC27CoreEdge@PAGE\n"
        "ldr x16, [x16, _CC27CoreEdge@PAGEOFF]\n"
        "cbz x16, 1f\n"
        "braaz x16\n"
        "1: mov x0, #0\n"
        "ret");
#else
    __asm__ volatile(
        "adrp x16, _CC27CoreEdge@PAGE\n"
        "ldr x16, [x16, _CC27CoreEdge@PAGEOFF]\n"
        "cbz x16, 1f\n"
        "br x16\n"
        "1: mov x0, #0\n"
        "ret");
#endif
}
}

namespace {

// Lock-free atomic route table entry: eliminates os_unfair_lock on backboardd hot path
struct AtomicRouteEntry {
    uint32_t atom;      // 0 = empty; published with __ATOMIC_RELEASE after metadata write
    uint8_t  kind;      // CC27RouteKind
    uint8_t  style;     // CC27GlassStyle
    uint8_t  shape;     // CC27GlassShape
    uint8_t  slotIndex;
    uint8_t  dark;
    uint8_t  pad[3];
};
static_assert(sizeof(AtomicRouteEntry) == 12, "AtomicRouteEntry size");

struct GuardRecord {
    uint32_t magic;
    uint32_t version;
    int64_t  boot;
    uint64_t lastMillis;
    uint32_t starts;
    uint32_t disabled;
};
static_assert(sizeof(GuardRecord) == 32, "GuardRecord size");

struct IdentityProbe {
    uint32_t magic;
    uint32_t version;
    uint64_t fingerprint;
    uint32_t stage;
    uint32_t reserved;
};
static_assert(sizeof(IdentityProbe) == 24, "IdentityProbe size");

struct LiveConfigSnapshot {
    uint32_t seq;
    uint32_t enabled;
    uint32_t perfTier;
    uint32_t debugLog;
    float    refractionMul;
    float    dispersionMul;
    float    rimGlowMul;
    float    rimShadeMul;
    float    clarityBoost;
};

CC27ResolvedSymbols gSymbols{};
AtomicRouteEntry gRouteTable[CC27_ROUTE_TABLE_CAPACITY]{};
uint32_t gRouteCount = 0;
os_unfair_lock gRegLock = OS_UNFAIR_LOCK_INIT;
LiveConfigSnapshot gConfig = {2, 1, (uint32_t)CC27PerfTierBalanced, 0, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f};

bool gInstalled = false;
bool gHooksAttempted = false;
bool gHooksInstalled = false;
unsigned gMajor = 0;
int gStatusToken = -1;

using IdentityFn = uintptr_t (*)(void *, void *);
using HookFn = void (*)(void *, void *, void **);
IdentityFn gPrevIdentity = nullptr;
CC27Render13Fn gPrevRender13 = nullptr;
CC27Render14Fn gPrevRender14 = nullptr;
HookFn gHookFn = nullptr;

// Forward declarations (every static function declared before first use)
static void LogMsg(const char *msg);
static void PublishStatusSlot(CC27BackendStatusCode code);
static NSDictionary *LoadPrefsDict(void);
static float PrefFloat(NSDictionary *d, NSString *k, float fallback, float lo, float hi);
static void ReloadPreferences(void);
static const AtomicRouteEntry *FindRouteLockFree(uint32_t atom);
static bool LookupRoute(uint32_t atom, CC27ResolvedRoute *out);
static uint32_t FilterAtom(void *filter);
static bool IsCustomAtom(void *filter);
static uintptr_t HookIdentity(void *self, void *filter);
static uintptr_t DirectIdentity(void *, void *);
static void HookRender13(void *s, void *f, uintptr_t o, void *c, float a, void *surf, float scale,
                         uintptr_t flags, uintptr_t x, uintptr_t y, uintptr_t z);
static void HookRender14(void *s, void *f, uintptr_t o, void *c, float a, void *surf, float scale,
                         double d, uintptr_t x, uintptr_t y, uintptr_t z);
static bool ReadGuard(GuardRecord &g);
static bool WriteAtomicFile(const char *path, const void *bytes, size_t len);
static bool StartCrashGuard(void);
static void ResetGuardCallback(CFNotificationCenterRef, void *, CFStringRef, const void *, CFDictionaryRef);
static bool WriteIdentityProbe(uintptr_t target, uint32_t stage);
static bool ResolveHookBackend(void);
static bool InstallHooks(void);
static void PrefsNotificationCallback(CFNotificationCenterRef, void *, CFStringRef, const void *, CFDictionaryRef);
static void RegisterAtom(const char *name, const void *descriptor,
                         CC27RouteKind kind, CC27GlassStyle style, CC27GlassShape shape,
                         uint8_t slotIndex, bool dark);
static void RegisterFilterSet(void);

static void LogMsg(const char *msg) {
    if (!__atomic_load_n(&gConfig.debugLog, __ATOMIC_RELAXED) || !msg) return;
    FILE *f = fopen(CC27_BACKBOARD_LOG_PATH, "a");
    if (f) {
        fprintf(f, "[CC27Backboard] %s\n", msg);
        fclose(f);
    }
}

static void PublishStatusSlot(CC27BackendStatusCode code) {
    if (gStatusToken < 0) {
        notify_register_check(CC27_STATUS_STATE_SLOT, &gStatusToken);
    }
    if (gStatusToken >= 0) {
        uint32_t tier = __atomic_load_n(&gConfig.perfTier, __ATOMIC_RELAXED);
        uint64_t packed = CC27PackStatusSlot(code, (CC27PerfTier)tier, (uint32_t)getpid());
        notify_set_state(gStatusToken, packed);
    }
}

static NSDictionary *LoadPrefsDict(void) {
    const char *plain = "/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist";
    using RootFn = const char *(*)(const char *);
    RootFn rootFn = (RootFn)dlsym(RTLD_DEFAULT, "jbroot");
    const char *resolved = rootFn ? rootFn(plain) : plain;
    NSDictionary *d = resolved ? [NSDictionary dictionaryWithContentsOfFile:[NSString stringWithUTF8String:resolved]] : nil;
    if ([d isKindOfClass:NSDictionary.class]) return d;
    NSDictionary *fb = [NSDictionary dictionaryWithContentsOfFile:@"/var/jb/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist"];
    return [fb isKindOfClass:NSDictionary.class] ? fb : @{};
}

static float PrefFloat(NSDictionary *d, NSString *k, float fallback, float lo, float hi) {
    id v = d[k];
    if (![v respondsToSelector:@selector(floatValue)]) return fallback;
    float f = [v floatValue];
    if (!isfinite(f)) return fallback;
    return fminf(fmaxf(f, lo), hi);
}

static void ReloadPreferences(void) {
    NSDictionary *d = LoadPrefsDict();
    bool masterOn = [d[@"CC27.Enabled"] respondsToSelector:@selector(boolValue)]
        ? [d[@"CC27.Enabled"] boolValue] : true;
    bool glassOn = [d[@"CC27.GlassEnabled"] respondsToSelector:@selector(boolValue)]
        ? [d[@"CC27.GlassEnabled"] boolValue] : true;
    int tierVal = [d[@"CC27.PerfTier"] respondsToSelector:@selector(intValue)]
        ? [d[@"CC27.PerfTier"] intValue] : (int)CC27PerfTierBalanced;
    if (tierVal < 0) tierVal = 0;
    if (tierVal > (int)CC27PerfTierHigh) tierVal = (int)CC27PerfTierHigh;

    float refMul  = PrefFloat(d, @"CC27.Refraction", 100.0f, 0.0f, 200.0f) / 100.0f;
    float dispMul = PrefFloat(d, @"CC27.Dispersion", 100.0f, 0.0f, 200.0f) / 100.0f;
    float glowMul = PrefFloat(d, @"CC27.RimGlow",    100.0f, 0.0f, 200.0f) / 100.0f;
    float shdMul  = PrefFloat(d, @"CC27.RimShade",   100.0f, 0.0f, 200.0f) / 100.0f;
    float clarity = PrefFloat(d, @"CC27.Clarity",    100.0f, 0.0f, 200.0f) / 100.0f;
    bool debug = [d[@"CC27.DebugLog"] respondsToSelector:@selector(boolValue)]
        ? [d[@"CC27.DebugLog"] boolValue] : false;

    // Seqlock publish for lock-free render-thread read
    os_unfair_lock_lock(&gRegLock);
    uint32_t s = __atomic_load_n(&gConfig.seq, __ATOMIC_RELAXED);
    __atomic_store_n(&gConfig.seq, s + 1u, __ATOMIC_RELEASE);
    gConfig.enabled = (masterOn && glassOn) ? 1u : 0u;
    gConfig.perfTier = (uint32_t)tierVal;
    gConfig.debugLog = debug ? 1u : 0u;
    gConfig.refractionMul = refMul;
    gConfig.dispersionMul = dispMul;
    gConfig.rimGlowMul = glowMul;
    gConfig.rimShadeMul = shdMul;
    gConfig.clarityBoost = clarity;
    __atomic_store_n(&gConfig.seq, s + 2u, __ATOMIC_RELEASE);
    os_unfair_lock_unlock(&gRegLock);

    if (gInstalled) {
        PublishStatusSlot((masterOn && glassOn) ? CC27BackendStatusReady : CC27BackendStatusDisabled);
    }
}

static const AtomicRouteEntry *FindRouteLockFree(uint32_t atom) {
    if (!atom) return nullptr;
    uint32_t count = __atomic_load_n(&gRouteCount, __ATOMIC_ACQUIRE);
    if (count > CC27_ROUTE_TABLE_CAPACITY) count = CC27_ROUTE_TABLE_CAPACITY;
    for (uint32_t i = 0; i < count; ++i) {
        uint32_t a = __atomic_load_n(&gRouteTable[i].atom, __ATOMIC_ACQUIRE);
        if (a == atom) return &gRouteTable[i];
    }
    return nullptr;
}

static bool LookupRoute(uint32_t atom, CC27ResolvedRoute *out) {
    if (!out) return false;
    const AtomicRouteEntry *e = FindRouteLockFree(atom);
    if (!e) return false;

    LiveConfigSnapshot snap{};
    for (unsigned attempt = 0; attempt < 4; ++attempt) {
        uint32_t s0 = __atomic_load_n(&gConfig.seq, __ATOMIC_ACQUIRE);
        if (s0 & 1u) continue;
        memcpy(&snap, &gConfig, sizeof(snap));
        uint32_t s1 = __atomic_load_n(&gConfig.seq, __ATOMIC_ACQUIRE);
        if (s0 == s1) break;
    }

    out->kind = (CC27RouteKind)e->kind;
    out->style = (CC27GlassStyle)e->style;
    out->shape = (CC27GlassShape)e->shape;
    out->slotIndex = e->slotIndex;
    out->dark = e->dark != 0;
    out->engineEnabled = snap.enabled != 0;
    out->perfTier = (CC27PerfTier)snap.perfTier;
    out->refractionMul = snap.refractionMul;
    out->dispersionMul = snap.dispersionMul;
    out->rimGlowMul = snap.rimGlowMul;
    out->rimShadeMul = snap.rimShadeMul;
    out->clarityBoost = snap.clarityBoost;
    return true;
}

static uint32_t FilterAtom(void *filter) {
    uint32_t atom = 0;
    if (filter) memcpy(&atom, static_cast<const char *>(filter) + (gMajor < 15 ? 0x14 : 0x18), sizeof(atom));
    return atom;
}

static bool IsCustomAtom(void *filter) {
    return FindRouteLockFree(FilterAtom(filter)) != nullptr;
}

static uintptr_t HookIdentity(void *self, void *filter) {
    return IsCustomAtom(filter) ? 0 : (gPrevIdentity ? gPrevIdentity(self, filter) : 0);
}

static uintptr_t DirectIdentity(void *, void *) {
    return 0;
}

static void HookRender13(void *s, void *f, uintptr_t o, void *c, float a, void *surf, float scale,
                         uintptr_t flags, uintptr_t x, uintptr_t y, uintptr_t z) {
    if (IsCustomAtom(f)) CC27Render13(s, f, o, c, a, surf, scale, flags, x, y, z);
    else if (gPrevRender13) gPrevRender13(s, f, o, c, a, surf, scale, flags, x, y, z);
}

static void HookRender14(void *s, void *f, uintptr_t o, void *c, float a, void *surf, float scale,
                         double d, uintptr_t x, uintptr_t y, uintptr_t z) {
    if (IsCustomAtom(f)) CC27Render14(s, f, o, c, a, surf, scale, d, x, y, z);
    else if (gPrevRender14) gPrevRender14(s, f, o, c, a, surf, scale, d, x, y, z);
}

static bool ReadGuard(GuardRecord &g) {
    int fd = open(CC27_BACKBOARD_GUARD_PATH, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    ssize_t n = read(fd, &g, sizeof(g));
    close(fd);
    return n == (ssize_t)sizeof(g) && g.magic == CC27_GUARD_MAGIC && g.version == 1u;
}

static bool WriteAtomicFile(const char *path, const void *bytes, size_t len) {
    char tmp[1024];
    snprintf(tmp, sizeof(tmp), "%s.%d.tmp", path, getpid());
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) return false;
    bool ok = write(fd, bytes, len) == (ssize_t)len;
    if (ok) fsync(fd);
    close(fd);
    if (ok && rename(tmp, path) == 0) return true;
    unlink(tmp);
    return false;
}

static bool StartCrashGuard(void) {
    struct timeval boot{};
    size_t size = sizeof(boot);
    int mib[] = {CTL_KERN, KERN_BOOTTIME};
    int64_t epoch = sysctl(mib, 2, &boot, &size, nullptr, 0) == 0 ? boot.tv_sec : 0;
    struct timespec ts{};
    uint64_t now = 0;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
        now = uint64_t(ts.tv_sec) * 1000ull + uint64_t(ts.tv_nsec) / 1000000ull;
    }
    GuardRecord g{};
    if (!ReadGuard(g) || !epoch || g.boot != epoch) {
        g = {CC27_GUARD_MAGIC, 1u, epoch, 0, 0, 0};
    } else if (g.disabled) {
        PublishStatusSlot(CC27BackendStatusSafeMode);
        return false;
    }
    g.starts = (!g.lastMillis || now < g.lastMillis || now - g.lastMillis > 60000ull) ? 1u : (g.starts + 1u);
    g.lastMillis = now;
    if (g.starts > 2u) {
        g.disabled = 1u;
        WriteAtomicFile(CC27_BACKBOARD_GUARD_PATH, &g, sizeof(g));
        PublishStatusSlot(CC27BackendStatusSafeMode);
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFSTR(CC27_NOTIFY_SAFE_MODE), nullptr, nullptr, true);
        LogMsg("Safe mode triggered after 3 rapid backboardd restarts");
        return false;
    }
    WriteAtomicFile(CC27_BACKBOARD_GUARD_PATH, &g, sizeof(g));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 45000000000ll),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        GuardRecord cur{};
        if (ReadGuard(cur) && cur.boot == epoch && !cur.disabled) {
            cur.starts = 0;
            cur.lastMillis = 0;
            WriteAtomicFile(CC27_BACKBOARD_GUARD_PATH, &cur, sizeof(cur));
        }
    });
    return true;
}

static void ResetGuardCallback(CFNotificationCenterRef, void *, CFStringRef, const void *, CFDictionaryRef) {
    unlink(CC27_BACKBOARD_GUARD_PATH);
    unlink(CC27_IDENTITY_PROBE_PATH);
}

static bool WriteIdentityProbe(uintptr_t target, uint32_t stage) {
    uintptr_t raw = CC27StripCode(target);
    uint64_t hash = raw ? 0x14650fb0739d0383ull : 0;
    if (raw) {
        for (unsigned i = 0; i < 32; ++i) {
            hash = (hash ^ ((const unsigned char *)raw)[i]) * 0x100000001b3ull;
        }
    }
    IdentityProbe p{CC27_PROBE_MAGIC, 1u, hash, stage, 0};
    return WriteAtomicFile(CC27_IDENTITY_PROBE_PATH, &p, sizeof(p));
}

static bool ResolveHookBackend(void) {
    gHookFn = (HookFn)dlsym(RTLD_DEFAULT, "MSHookFunction");
    if (gHookFn) return true;
    const char *paths[] = {
        "/usr/lib/libellekit.dylib",
        "/usr/lib/libsubstrate.dylib",
        "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
        "/var/jb/usr/lib/libellekit.dylib",
        "/var/jb/usr/lib/libsubstrate.dylib",
        "libellekit.dylib",
        "libsubstrate.dylib",
    };
    using RootFn = const char *(*)(const char *);
    RootFn rootFn = (RootFn)dlsym(RTLD_DEFAULT, "jbroot");
    for (const char *path : paths) {
        const char *resolved = (path[0] == '/' && rootFn) ? rootFn(path) : path;
        if (!resolved) continue;
        void *handle = dlopen(resolved, RTLD_NOW | RTLD_GLOBAL);
        if (handle) gHookFn = (HookFn)dlsym(handle, "MSHookFunction");
        if (gHookFn) return true;
    }
    return false;
}

static bool InstallHooks(void) {
    if (gHooksAttempted) return gHooksInstalled;
    gHooksAttempted = true;
    if (!ResolveHookBackend()) {
        LogMsg("MSHookFunction unavailable");
        return false;
    }
    uintptr_t identity = gSymbols.gaussianVtable[0];
    uintptr_t render = gSymbols.gaussianVtable[gSymbols.renderSlot];
    bool skipAll = access(CC27_IDENTITY_PROBE_PATH, F_OK) == 0;

    void *prev = nullptr;
    if (!skipAll && WriteIdentityProbe(identity, 0)) {
        gHookFn((void *)CC27StripCode(identity), (void *)CC27StripCode((uintptr_t)&HookIdentity), &prev);
        unlink(CC27_IDENTITY_PROBE_PATH);
        gPrevIdentity = (IdentityFn)CC27MakeCallable((uintptr_t)prev);
    } else {
        gPrevIdentity = (IdentityFn)CC27MakeCallable(identity);
    }
    if (!gPrevIdentity) return false;

    if (gSymbols.edgeInfoSlot >= 0) {
        uintptr_t edge = gSymbols.gaussianVtable[gSymbols.edgeInfoSlot];
        prev = nullptr;
        if (!skipAll && WriteIdentityProbe(edge, 1)) {
            gHookFn((void *)CC27StripCode(edge), (void *)CC27StripCode((uintptr_t)&CC27EdgeForward), &prev);
            unlink(CC27_IDENTITY_PROBE_PATH);
            CC27CoreEdge = CC27MakeCallable((uintptr_t)prev);
        } else {
            CC27CoreEdge = CC27MakeCallable(edge);
        }
    }

    prev = nullptr;
    if (!skipAll && WriteIdentityProbe(render, 2)) {
        uintptr_t replacement = (gMajor < 15) ? (uintptr_t)&HookRender14 : (uintptr_t)&HookRender13;
        gHookFn((void *)CC27StripCode(render), (void *)CC27StripCode(replacement), &prev);
        unlink(CC27_IDENTITY_PROBE_PATH);
        prev = CC27MakeCallable((uintptr_t)prev);
    } else {
        prev = CC27MakeCallable(render);
    }
    if (gMajor < 15) gPrevRender14 = (CC27Render14Fn)prev;
    else gPrevRender13 = (CC27Render13Fn)prev;
    gHooksInstalled = (prev != nullptr);
    return gHooksInstalled;
}

static void PrefsNotificationCallback(CFNotificationCenterRef, void *, CFStringRef, const void *, CFDictionaryRef) {
    ReloadPreferences();
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR(CC27_NOTIFY_PARAMS_RELOAD), nullptr, nullptr, true);
}

static void RegisterAtom(const char *name, const void *descriptor,
                         CC27RouteKind kind, CC27GlassStyle style, CC27GlassShape shape,
                         uint8_t slotIndex, bool dark) {
    if (!name || !descriptor || !gSymbols.internAtom || !gSymbols.addFilter) return;
    uint32_t atom = gSymbols.internAtom(name);
    if (!atom) return;

    bool shouldAdd = false;
    os_unfair_lock_lock(&gRegLock);
    uint32_t count = gRouteCount;
    bool exists = false;
    for (uint32_t i = 0; i < count; ++i) {
        if (gRouteTable[i].atom == atom) {
            exists = true;
            break;
        }
    }
    if (!exists && count < CC27_ROUTE_TABLE_CAPACITY) {
        gRouteTable[count].kind = (uint8_t)kind;
        gRouteTable[count].style = (uint8_t)style;
        gRouteTable[count].shape = (uint8_t)shape;
        gRouteTable[count].slotIndex = slotIndex;
        gRouteTable[count].dark = dark ? 1u : 0u;
        __atomic_store_n(&gRouteTable[count].atom, atom, __ATOMIC_RELEASE);
        __atomic_store_n(&gRouteCount, count + 1u, __ATOMIC_RELEASE);
        shouldAdd = true;
    }
    os_unfair_lock_unlock(&gRegLock);

    if (shouldAdd) gSymbols.addFilter(atom, descriptor);
}

static void RegisterFilterSet(void) {
    if (gInstalled) return;
    if (!gSymbols.filterTableSlot || !gSymbols.gaussianVtable) return;
#if __has_feature(ptrauth_calls)
    const bool hookMode = true;
#else
    const bool hookMode = (gMajor < 15 || gMajor >= 17 || gSymbols.edgeInfoSlot < 0);
#endif
    if (hookMode && !InstallHooks()) {
        LogMsg("Hook installation failed");
        return;
    }
    if (!*gSymbols.filterTableSlot) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250000000ll),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            RegisterFilterSet();
        });
        return;
    }

    const void *descriptor = gSymbols.gaussianDescriptor;
    if (!hookMode) {
        gPrevRender13 = (CC27Render13Fn)CC27MakeCallable(gSymbols.gaussianVtable[gSymbols.renderSlot]);
        CC27CoreEdge = CC27MakeCallable(gSymbols.gaussianVtable[gSymbols.edgeInfoSlot]);
        if (!gPrevRender13 || !CC27CoreEdge) return;
        uintptr_t *vtable = (uintptr_t *)mmap(nullptr, 0xb0, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (vtable == MAP_FAILED) return;
        memcpy(vtable, gSymbols.gaussianVtable, 0xb0);
        vtable[0] = CC27StripCode((uintptr_t)&DirectIdentity);
        vtable[gSymbols.edgeInfoSlot] = CC27StripCode((uintptr_t)&CC27EdgeForward);
        vtable[gSymbols.renderSlot] = CC27StripCode((uintptr_t)&CC27Render13);
        uintptr_t *ctx = (uintptr_t *)mmap(nullptr, 0x100, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (ctx == MAP_FAILED) { munmap(vtable, 0xb0); return; }
        ctx[0] = (uintptr_t)vtable;
        descriptor = ctx;
    }

    CC27RendererBindings bindings{};
    bindings.layout = CC27RenderLayoutForOS(gMajor, gSymbols.commandBufferOffset);
    bindings.lookupRoute = &LookupRoute;
    bindings.previousRender13 = gPrevRender13;
    bindings.previousRender14 = gPrevRender14;
    bindings.stopEncoders = gSymbols.stopEncoders;
    bindings.logMessage = &LogMsg;
    if (!CC27RenderConfigure(&bindings)) return;

    // 1. Register 4 styles x 2 shapes x 2 appearances x 2 refresh variants = 32 lock-free zero-IPC routes
    const struct { const char *name; CC27GlassStyle style; } styles[] = {
        { "frost",   CC27GlassStyleFrost },
        { "clear",   CC27GlassStyleClear },
        { "subdued", CC27GlassStyleSubdued },
        { "gallery", CC27GlassStyleGallery },
    };
    const struct { const char *name; CC27GlassShape shape; } shapes[] = {
        { "squircle", CC27GlassShapeSquircle },
        { "capsule",  CC27GlassShapeCapsule },
    };
    char buf[128];
    for (const auto &st : styles) {
        for (const auto &sh : shapes) {
            snprintf(buf, sizeof(buf), CC27_FILTER_PREFIX "%s.%s.light", st.name, sh.name);
            RegisterAtom(buf, descriptor, CC27RoutePreset, st.style, sh.shape, 0, false);
            snprintf(buf, sizeof(buf), CC27_FILTER_PREFIX "%s.%s.light.r", st.name, sh.name);
            RegisterAtom(buf, descriptor, CC27RoutePreset, st.style, sh.shape, 0, false);
            snprintf(buf, sizeof(buf), CC27_FILTER_PREFIX "%s.%s.dark", st.name, sh.name);
            RegisterAtom(buf, descriptor, CC27RoutePreset, st.style, sh.shape, 0, true);
            snprintf(buf, sizeof(buf), CC27_FILTER_PREFIX "%s.%s.dark.r", st.name, sh.name);
            RegisterAtom(buf, descriptor, CC27RoutePreset, st.style, sh.shape, 0, true);
        }
    }

    // 2. Register 16 customizable live-parameter slots (light + dark = 32 routes)
    for (uint8_t s = 0; s < CC27_MAX_PARAM_SLOTS; ++s) {
        snprintf(buf, sizeof(buf), CC27_FILTER_PREFIX "slot.%u.light", (unsigned)s);
        RegisterAtom(buf, descriptor, CC27RouteCustomSlot, CC27GlassStyleFrost, CC27GlassShapeSquircle, s, false);
        snprintf(buf, sizeof(buf), CC27_FILTER_PREFIX "slot.%u.dark", (unsigned)s);
        RegisterAtom(buf, descriptor, CC27RouteCustomSlot, CC27GlassStyleFrost, CC27GlassShapeSquircle, s, true);
    }

    gInstalled = true;
    bool active = (__atomic_load_n(&gConfig.enabled, __ATOMIC_RELAXED) != 0);
    PublishStatusSlot(active ? CC27BackendStatusReady : CC27BackendStatusDisabled);
    LogMsg("CC27Backboard registered 64 lock-free Liquid Glass filter routes");
}

} // namespace

void CC27BackboardRegisterBootstrap(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *proc = NSProcessInfo.processInfo.processName;
        if (![proc isEqualToString:@"backboardd"]) return;
        gMajor = (unsigned)NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
        ReloadPreferences();

        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nullptr,
            &ResetGuardCallback,
            CFSTR(CC27_NOTIFY_RESET_GUARD),
            nullptr,
            CFNotificationSuspensionBehaviorDeliverImmediately);

        if (!StartCrashGuard()) return;
        if (!CC27ResolveSymbols(&gSymbols, gMajor)) {
            LogMsg(CC27ResolverLastError());
            PublishStatusSlot(CC27BackendStatusOffline);
            return;
        }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nullptr,
            &PrefsNotificationCallback,
            CFSTR(CC27_NOTIFY_PREFS_CHANGED),
            nullptr,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        RegisterFilterSet();
    });
}

__attribute__((constructor))
static void CC27BackboardEntry(void) {
    @autoreleasepool {
        CC27BackboardRegisterBootstrap();
    }
}
