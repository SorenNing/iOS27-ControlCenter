#import "CC27BackboardRender.h"
#import <os/lock.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <math.h>
#include <string.h>
#include <time.h>

#define CC27_UOFF(f, n) static_assert(offsetof(CC27GlassUniforms, f) == (n), #f)
CC27_UOFF(resolution, 0x00);
CC27_UOFF(outputResolution, 0x08);
CC27_UOFF(radiusPx, 0x10);
CC27_UOFF(bezelWidthPx, 0x14);
CC27_UOFF(glassThickness, 0x18);
CC27_UOFF(refractionScale, 0x1c);
CC27_UOFF(dispersionStrength, 0x20);
CC27_UOFF(microBlurPx, 0x24);
CC27_UOFF(lumaBoost, 0x28);
CC27_UOFF(saturationBoost, 0x2c);
CC27_UOFF(rimGlowStrength, 0x30);
CC27_UOFF(rimShadeStrength, 0x34);
CC27_UOFF(backdropZoom, 0x38);
CC27_UOFF(shapeKind, 0x3c);
CC27_UOFF(styleKind, 0x40);
CC27_UOFF(isDark, 0x44);
CC27_UOFF(opacity, 0x48);
CC27_UOFF(pad0, 0x4c);
CC27_UOFF(tintColor, 0x50);
static_assert(sizeof(CC27GlassUniforms) == 0x60, "CC27GlassUniforms must be 96 bytes");
#undef CC27_UOFF

static const char kCC27ShaderSource[] = {
#include "CC27GlassShader.inc"
    0
};

#ifdef CC27_HAS_PRECOMPILED_METALLIB
#include "CC27GlassMetallib.inc"
#endif

namespace {

struct RenderCall {
    void *self;
    void *filter;
    uintptr_t opaque2;
    void *context;
    float opacity;
    void *surface;
    float scale;
    uintptr_t flags;
    uintptr_t tail0;
    uintptr_t tail1;
    uintptr_t tail2;
    bool legacy;
    double opaqueD2;
};

struct Lock {
    os_unfair_lock *lock;
    explicit Lock(os_unfair_lock *p) : lock(p) { os_unfair_lock_lock(lock); }
    ~Lock() { os_unfair_lock_unlock(lock); }
    Lock(const Lock &) = delete;
    Lock &operator=(const Lock &) = delete;
};

CC27RendererBindings gBindings{};
bool gConfigured = false;
os_unfair_lock gLibraryLock = OS_UNFAIR_LOCK_INIT;
os_unfair_lock gPoolLock = OS_UNFAIR_LOCK_INIT;
os_unfair_lock gDiagLock = OS_UNFAIR_LOCK_INIT;
bool gLibraryAttempted = false;
id<MTLLibrary> gLibrary = nil;
id<MTLDevice> gLibraryDevice = nil;
NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *gPipelines = nil;
const CC27ParamsPoolFile *gParamsMap = nullptr;
uint32_t gDiagSuccessCount = 0;
uint32_t gDiagFailureCount = 0;

// Forward declarations (every static function declared before first use)
static void Log(const char *msg);
static void LogError(NSString *prefix, NSError *error);
static void RecordRenderTelemetry(bool ok, const char *reason, uint32_t srcW, uint32_t srcH,
                                  uint32_t dstW, uint32_t dstH, NSUInteger srcUsage, NSUInteger dstUsage);
static void EnsureParamsMapping(void);
static bool ReadParamSlot(uint8_t slotIdx, CC27SlotParams &out);
static void RunStock(const RenderCall &a);
static bool DimensionCompatible(NSUInteger src, NSUInteger dst);
static bool IsFullscreenFramebuffer(NSUInteger w, NSUInteger h);
static bool UsageAllowsRead(MTLTextureUsage usage);
static bool UsageAllowsRenderTarget(MTLTextureUsage usage);
static void PopulateUniforms(CC27GlassUniforms &u, const CC27ResolvedRoute &route,
                             float scale, float opacity);
static void ExecuteRender(const RenderCall &a);

template<class T>
static T ReadMem(const void *base, ptrdiff_t offset) {
    T val{};
    memcpy(&val, static_cast<const uint8_t *>(base) + offset, sizeof(val));
    return val;
}

static id ReadObj(const void *base, ptrdiff_t offset) {
    if (!base || offset < 0) return nil;
    uintptr_t raw = ReadMem<uintptr_t>(base, offset);
    if (raw < 0x10000u) return nil;
    return (__bridge id)(void *)raw;
}

static void Log(const char *msg) {
    if (gBindings.logMessage && msg) gBindings.logMessage(msg);
}

static void LogError(NSString *prefix, NSError *error) {
    Log([[NSString stringWithFormat:@"%@: %@", prefix, error.localizedDescription ?: @"unknown"] UTF8String]);
}

static void RecordRenderTelemetry(bool ok, const char *reason, uint32_t srcW, uint32_t srcH,
                                  uint32_t dstW, uint32_t dstH, NSUInteger srcUsage, NSUInteger dstUsage) {
    Lock guard(&gDiagLock);
    if (ok) {
        if (gDiagSuccessCount >= 8) return;
        ++gDiagSuccessCount;
    } else {
        if (gDiagFailureCount >= 64) return;
        ++gDiagFailureCount;
    }
    char jsonBuf[512];
    int n = snprintf(jsonBuf, sizeof(jsonBuf),
                     "{\"version\":\"%s\",\"ok\":%s,\"reason\":\"%s\",\"src\":[%u,%u],\"dst\":[%u,%u],"
                     "\"srcUsage\":%lu,\"dstUsage\":%lu,\"successLogged\":%u,\"failureLogged\":%u}\n",
                     CC27_VERSION_STRING, ok ? "true" : "false", reason ? reason : "none",
                     srcW, srcH, dstW, dstH,
                     (unsigned long)srcUsage, (unsigned long)dstUsage,
                     gDiagSuccessCount, gDiagFailureCount);
    if (n <= 0 || (size_t)n >= sizeof(jsonBuf)) return;
    int fd = open(CC27_RENDER_STATE_PATH, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd >= 0) {
        (void)write(fd, jsonBuf, (size_t)n);
        close(fd);
    }
}

static void EnsureParamsMapping(void) {
    if (gParamsMap) return;
    int fd = open(CC27_PARAMS_POOL_PATH, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return;
    struct stat st{};
    if (fstat(fd, &st) == 0 && (size_t)st.st_size >= sizeof(CC27ParamsPoolFile)) {
        void *p = mmap(nullptr, sizeof(CC27ParamsPoolFile), PROT_READ, MAP_SHARED, fd, 0);
        if (p != MAP_FAILED) {
            const auto *hdr = static_cast<const CC27ParamsPoolFile *>(p);
            if (hdr->magic == CC27_PARAMS_POOL_MAGIC && hdr->version == CC27_PROTOCOL_VERSION) {
                gParamsMap = hdr;
            } else {
                munmap(p, sizeof(CC27ParamsPoolFile));
            }
        }
    }
    close(fd);
}

static bool ReadParamSlot(uint8_t slotIdx, CC27SlotParams &out) {
    if (slotIdx >= CC27_MAX_PARAM_SLOTS) return false;
    Lock guard(&gPoolLock);
    EnsureParamsMapping();
    if (!gParamsMap) return false;
    const CC27SlotParams *src = &gParamsMap->slots[slotIdx];
    for (unsigned attempt = 0; attempt < 3; ++attempt) {
        uint64_t seq0 = __atomic_load_n(&src->sequence, __ATOMIC_ACQUIRE);
        if (!seq0 || (seq0 & 1ULL)) continue;
        memcpy(&out, src, sizeof(out));
        uint64_t seq1 = __atomic_load_n(&src->sequence, __ATOMIC_ACQUIRE);
        if (seq0 == seq1 && !(seq1 & 1ULL)) {
            return out.active != 0;
        }
    }
    return false;
}

static void RunStock(const RenderCall &a) {
    if (a.legacy && gBindings.previousRender14) {
        gBindings.previousRender14(a.self, a.filter, a.opaque2, a.context, a.opacity,
                                   a.surface, 0.0f, a.opaqueD2, a.tail0, a.tail1, a.tail2);
    } else if (gBindings.previousRender13) {
        gBindings.previousRender13(a.self, a.filter, a.opaque2, a.context, a.opacity,
                                   a.surface, 0.0f, a.flags, a.tail0, a.tail1, a.tail2);
    }
}

static bool DimensionCompatible(NSUInteger src, NSUInteger dst) {
    if (src < 8 || dst < 8) return false;
    // Accept normal tile-aligned / padded local surfaces while rejecting full-screen framebuffer swaps
    NSUInteger hi = src > dst ? src : dst;
    NSUInteger lo = src > dst ? dst : src;
    return (hi - lo <= 256) || (hi <= lo * 2);
}

static bool IsFullscreenFramebuffer(NSUInteger w, NSUInteger h) {
    return (w >= 1000 && h >= 2000) || (w >= 2000 && h >= 1000);
}

static bool UsageAllowsRead(MTLTextureUsage usage) {
    return (usage == MTLTextureUsageUnknown) || ((usage & MTLTextureUsageShaderRead) != 0);
}

static bool UsageAllowsRenderTarget(MTLTextureUsage usage) {
    return (usage == MTLTextureUsageUnknown) || ((usage & MTLTextureUsageRenderTarget) != 0);
}

static void PopulateUniforms(CC27GlassUniforms &u, const CC27ResolvedRoute &route,
                             float scale, float opacity) {
    // Compute optical radii strictly in output tile dimensions (prevents half-arch clipping)
    const float shortest = fminf(u.outputResolution.x, u.outputResolution.y);
    const float pxPerPt = fmaxf(scale * 2.0f, 0.5f);
    const bool eco = (route.perfTier == CC27PerfTierEco);
    const float dispTierMul = eco ? 0.0f : ((route.perfTier == CC27PerfTierHigh) ? 1.25f : 1.0f);

    u.isDark = route.dark ? 1.0f : 0.0f;
    u.opacity = fminf(fmaxf(opacity, 0.0f), 1.0f);
    u.pad0 = 0.0f;
    u.shapeKind = (float)route.shape;
    u.styleKind = (float)route.style;
    u.backdropZoom = 1.02f;

    if (route.kind == CC27RouteCustomSlot) {
        CC27SlotParams sp{};
        if (ReadParamSlot(route.slotIndex, sp)) {
            u.styleKind = (float)sp.styleKind;
            u.shapeKind = (float)sp.shapeKind;
            u.radiusPx = fminf(fmaxf(sp.cornerRadiusPt * pxPerPt, 1.0f), shortest * 0.5f);
            u.bezelWidthPx = fminf(fmaxf(sp.bezelWidthPt * pxPerPt, 2.0f), shortest * 0.48f);
            u.glassThickness = fmaxf(sp.glassThickness, 2.0f);
            u.refractionScale = fmaxf(sp.refractionScale, 0.0f) * route.refractionMul;
            u.dispersionStrength = fmaxf(sp.dispersionStrength, 0.0f) * route.dispersionMul * dispTierMul;
            u.microBlurPx = eco ? 0.0f : fmaxf(sp.microBlurPt * pxPerPt, 0.0f);
            u.lumaBoost = fminf(fmaxf(sp.lumaBoost, 0.0f), 1.0f);
            u.saturationBoost = fminf(fmaxf(sp.saturationBoost, 0.8f), 1.6f);
            u.rimGlowStrength = fmaxf(sp.rimGlowStrength, 0.0f) * route.rimGlowMul;
            u.rimShadeStrength = fmaxf(sp.rimShadeStrength, 0.0f) * route.rimShadeMul;
            u.backdropZoom = (isfinite(sp.backdropZoom) && sp.backdropZoom > 0.5f) ? sp.backdropZoom : 1.02f;
            const float *t = route.dark ? sp.tintDark : sp.tintLight;
            u.tintColor = CC27Float4{t[0], t[1], t[2], t[3]};
            return;
        }
    }

    u.glassThickness = 20.0f;
    u.bezelWidthPx = fminf(15.0f * pxPerPt, shortest * 0.44f);
    u.radiusPx = (route.shape == CC27GlassShapeSquircle)
        ? fminf(28.0f * pxPerPt, shortest * 0.5f)
        : (shortest * 0.5f);

    switch (route.style) {
        case CC27GlassStyleClear:
            u.refractionScale    = 2.15f * route.refractionMul;
            u.dispersionStrength = 1.15f * route.dispersionMul * dispTierMul;
            u.microBlurPx        = 0.0f;
            u.lumaBoost          = 0.25f * route.clarityBoost;
            u.saturationBoost    = route.dark ? 1.18f : 1.14f;
            u.rimGlowStrength    = 1.15f * route.rimGlowMul;
            u.rimShadeStrength   = 1.05f * route.rimShadeMul;
            u.tintColor = route.dark ? CC27Float4{0.10f, 0.12f, 0.16f, 0.07f}
                                     : CC27Float4{0.97f, 0.98f, 1.00f, 0.06f};
            break;

        case CC27GlassStyleSubdued:
            u.refractionScale    = 1.25f * route.refractionMul;
            u.dispersionStrength = 0.45f * route.dispersionMul * dispTierMul;
            u.microBlurPx        = eco ? 0.0f : (1.1f * pxPerPt);
            u.lumaBoost          = 0.42f * route.clarityBoost;
            u.saturationBoost    = route.dark ? 1.10f : 1.06f;
            u.rimGlowStrength    = 0.78f * route.rimGlowMul;
            u.rimShadeStrength   = 0.85f * route.rimShadeMul;
            u.tintColor = route.dark ? CC27Float4{0.11f, 0.12f, 0.15f, 0.18f}
                                     : CC27Float4{0.94f, 0.96f, 0.99f, 0.14f};
            break;

        case CC27GlassStyleGallery:
            u.refractionScale    = 1.55f * route.refractionMul;
            u.dispersionStrength = 0.70f * route.dispersionMul * dispTierMul;
            u.microBlurPx        = eco ? 0.0f : (1.4f * pxPerPt);
            u.lumaBoost          = 0.55f * route.clarityBoost;
            u.saturationBoost    = route.dark ? 1.12f : 1.10f;
            u.rimGlowStrength    = 0.95f * route.rimGlowMul;
            u.rimShadeStrength   = 0.95f * route.rimShadeMul;
            u.tintColor = route.dark ? CC27Float4{0.14f, 0.16f, 0.20f, 0.20f}
                                     : CC27Float4{0.96f, 0.97f, 1.00f, 0.16f};
            break;

        case CC27GlassStyleFrost:
        default:
            u.refractionScale    = 1.85f * route.refractionMul;
            u.dispersionStrength = 0.95f * route.dispersionMul * dispTierMul;
            u.microBlurPx        = eco ? 0.0f : (1.25f * pxPerPt);
            u.lumaBoost          = 0.52f * route.clarityBoost;
            u.saturationBoost    = route.dark ? 1.16f : 1.12f;
            u.rimGlowStrength    = 1.05f * route.rimGlowMul;
            u.rimShadeStrength   = 1.00f * route.rimShadeMul;
            u.tintColor = route.dark ? CC27Float4{0.12f, 0.13f, 0.17f, 0.14f}
                                     : CC27Float4{0.96f, 0.97f, 1.00f, 0.11f};
            break;
    }
}

static void ExecuteRender(const RenderCall &a) {
    if (!gConfigured) {
        RunStock(a);
        return;
    }
    const CC27RendererLayout &layout = gBindings.layout;
    if (layout.commandBufferOffset < 0 || layout.sourceTextureOffset < 0 ||
        layout.contextDestinationOffset < 0 || layout.destinationTextureOffset < 0) {
        RunStock(a);
        return;
    }

    uint32_t atom = a.filter ? ReadMem<uint32_t>(a.filter, layout.filterAtomOffset) : 0;
    CC27ResolvedRoute route{};
    if (!gBindings.lookupRoute || !gBindings.lookupRoute(atom, &route) || !route.engineEnabled) {
        RunStock(a);
        return;
    }

    // Step 1: Run stock gaussian pass at scale=0 so QuartzCore allocates and binds destination surface.
    RunStock(a);

    // Step 2: Read post-stock source & destination textures (never blit destination -> avoids black tiles).
    id<MTLTexture> source = ReadObj(a.surface, layout.sourceTextureOffset);
    void *destSurface = ReadMem<void *>(a.context, layout.contextDestinationOffset);
    if (!source || reinterpret_cast<uintptr_t>(destSurface) < 0x10000u) {
        RecordRenderTelemetry(false, "post-stock-surface-missing", 0, 0, 0, 0, 0, 0);
        return;
    }
    id<MTLTexture> destination = ReadObj(destSurface, layout.destinationTextureOffset);
    if (!destination || !source.device || !destination.device ||
        source.device != destination.device || source == destination ||
        !source.width || !source.height || !destination.width || !destination.height) {
        RecordRenderTelemetry(false, "surface-or-device-invalid",
                              (uint32_t)source.width, (uint32_t)source.height,
                              destination ? (uint32_t)destination.width : 0,
                              destination ? (uint32_t)destination.height : 0,
                              source.usage, destination ? destination.usage : 0);
        return;
    }
    id<MTLDevice> device = source.device;
    if (!UsageAllowsRead(source.usage) || !UsageAllowsRenderTarget(destination.usage)) {
        RecordRenderTelemetry(false, "texture-usage-incompatible",
                              (uint32_t)source.width, (uint32_t)source.height,
                              (uint32_t)destination.width, (uint32_t)destination.height,
                              source.usage, destination.usage);
        return;
    }
    if (IsFullscreenFramebuffer(destination.width, destination.height) ||
        !DimensionCompatible(source.width, destination.width) ||
        !DimensionCompatible(source.height, destination.height)) {
        RecordRenderTelemetry(false, "dimension-incompatible",
                              (uint32_t)source.width, (uint32_t)source.height,
                              (uint32_t)destination.width, (uint32_t)destination.height,
                              source.usage, destination.usage);
        return;
    }
    if (!CC27RenderEnsureLibrary(device)) {
        RecordRenderTelemetry(false, "metal-library-unavailable",
                              (uint32_t)source.width, (uint32_t)source.height,
                              (uint32_t)destination.width, (uint32_t)destination.height,
                              source.usage, destination.usage);
        return;
    }

    if (!gBindings.stopEncoders) return;
    gBindings.stopEncoders(a.context);

    id<MTLCommandBuffer> command = ReadObj(a.context, layout.commandBufferOffset);
    if (!command || command.device != device) {
        RecordRenderTelemetry(false, "command-buffer-missing",
                              (uint32_t)source.width, (uint32_t)source.height,
                              (uint32_t)destination.width, (uint32_t)destination.height,
                              source.usage, destination.usage);
        return;
    }
    const MTLCommandBufferStatus cmdStatus = command.status;
    if (cmdStatus != MTLCommandBufferStatusNotEnqueued &&
        cmdStatus != MTLCommandBufferStatusEnqueued) {
        RecordRenderTelemetry(false, "command-buffer-already-committed",
                              (uint32_t)source.width, (uint32_t)source.height,
                              (uint32_t)destination.width, (uint32_t)destination.height,
                              source.usage, destination.usage);
        return;
    }

    id<MTLRenderPipelineState> pipeline = CC27RenderPipeline(device, destination.pixelFormat);
    if (!pipeline) {
        RecordRenderTelemetry(false, "pipeline-missing",
                              (uint32_t)source.width, (uint32_t)source.height,
                              (uint32_t)destination.width, (uint32_t)destination.height,
                              source.usage, destination.usage);
        return;
    }

    CC27GlassUniforms uniforms{};
    uniforms.resolution = {float(source.width), float(source.height)};
    uniforms.outputResolution = {float(destination.width), float(destination.height)};
    PopulateUniforms(uniforms, route, a.scale, a.opacity);

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = destination;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
    if (!encoder) {
        RecordRenderTelemetry(false, "encoder-creation-failed",
                              (uint32_t)source.width, (uint32_t)source.height,
                              (uint32_t)destination.width, (uint32_t)destination.height,
                              source.usage, destination.usage);
        return;
    }

    [encoder setRenderPipelineState:pipeline];
    [encoder setFragmentTexture:source atIndex:0];
    [encoder setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];

    RecordRenderTelemetry(true, "encoded-success",
                          (uint32_t)source.width, (uint32_t)source.height,
                          (uint32_t)destination.width, (uint32_t)destination.height,
                          source.usage, destination.usage);
}

} // namespace

CC27RendererLayout CC27RenderLayoutForOS(unsigned major, ptrdiff_t commandBufferOffset) {
    CC27RendererLayout l{};
    l.filterAtomOffset = major < 15 ? 0x14 : 0x18;
    l.sourceTextureOffset = l.destinationTextureOffset = major < 17 ? 0x58 : 0x60;
    l.contextDestinationOffset = major == 16 ? 0x110 :
        ((major >= 18 || major == 15) ? 0x108 : 0xf8);
    l.commandBufferOffset = commandBufferOffset;
    return l;
}

bool CC27RenderConfigure(const CC27RendererBindings *bindings) {
    if (!bindings || !bindings->lookupRoute ||
        (!bindings->previousRender13 && !bindings->previousRender14) ||
        !bindings->stopEncoders || bindings->layout.filterAtomOffset < 0 ||
        bindings->layout.sourceTextureOffset < 0 ||
        bindings->layout.destinationTextureOffset < 0 ||
        bindings->layout.contextDestinationOffset < 0) {
        return false;
    }
    gBindings = *bindings;
    gPipelines = [NSMutableDictionary dictionary];
    gConfigured = true;
    return true;
}

bool CC27RenderEnsureLibrary(id<MTLDevice> device) {
    Lock guard(&gLibraryLock);
    if (gLibrary && gLibraryDevice == device) return true;
    if (gLibraryDevice != device) {
        gLibraryAttempted = false;
        gLibrary = nil;
        gLibraryDevice = device;
        [gPipelines removeAllObjects];
    }
    if (!gLibraryAttempted) {
        gLibraryAttempted = true;
        NSError *error = nil;
#ifdef CC27_HAS_PRECOMPILED_METALLIB
        if (kCC27MetallibSize > 0) {
            dispatch_data_t data = dispatch_data_create(
                kCC27MetallibBytes, kCC27MetallibSize, nullptr, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
            if (data) {
                gLibrary = [device newLibraryWithData:data error:&error];
                if (gLibrary) {
                    Log("CC27 precompiled metallib loaded");
                    return true;
                }
                LogError(@"CC27 precompiled metallib fallback to source", error);
                error = nil;
            }
        }
#endif
        NSString *source = [NSString stringWithUTF8String:kCC27ShaderSource];
        gLibrary = [device newLibraryWithSource:source options:nil error:&error];
        if (!gLibrary) LogError(@"CC27 Metal shader compile failed", error);
        else Log("CC27 source Metal shader library ready");
    }
    return gLibrary != nil;
}

id<MTLRenderPipelineState> CC27RenderPipeline(id<MTLDevice> device, MTLPixelFormat format) {
    if (!CC27RenderEnsureLibrary(device)) return nil;
    Lock guard(&gLibraryLock);
    if (!gPipelines) return nil;
    id<MTLRenderPipelineState> pipeline = gPipelines[@(format)];
    if (pipeline) return pipeline;

    id<MTLFunction> vtx = [gLibrary newFunctionWithName:@"cc27GlassVertex"];
    id<MTLFunction> frg = [gLibrary newFunctionWithName:@"cc27GlassFragment"];
    if (!vtx || !frg) return nil;

    MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = vtx;
    desc.fragmentFunction = frg;
    desc.colorAttachments[0].pixelFormat = format;
    NSError *error = nil;
    pipeline = [device newRenderPipelineStateWithDescriptor:desc error:&error];
    if (pipeline) gPipelines[@(format)] = pipeline;
    else LogError([NSString stringWithFormat:@"CC27 pipeline error fmt=%lu", (unsigned long)format], error);
    return pipeline;
}

void CC27Render13(void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
                  void *surface, float scale, uintptr_t flags, uintptr_t a, uintptr_t b, uintptr_t c) {
    @autoreleasepool {
        RenderCall call{self, filter, opaque2, context, opacity, surface, scale, flags, a, b, c, false, 0.0};
        ExecuteRender(call);
    }
}

void CC27Render14(void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
                  void *surface, float scale, double d2, uintptr_t a, uintptr_t b, uintptr_t c) {
    @autoreleasepool {
        RenderCall call{self, filter, opaque2, context, opacity, surface, scale, 0, a, b, c, true, d2};
        ExecuteRender(call);
    }
}
