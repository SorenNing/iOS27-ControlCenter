#pragma once
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "../common/CC27Protocol.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CC27Float2 { float x, y; } CC27Float2;
typedef struct __attribute__((aligned(16))) CC27Float4 { float x, y, z, w; } CC27Float4;

typedef struct CC27GlassUniforms {
    CC27Float2 resolution;         // 0x00
    CC27Float2 outputResolution;   // 0x08
    float      radiusPx;           // 0x10
    float      bezelWidthPx;       // 0x14
    float      glassThickness;     // 0x18
    float      refractionScale;    // 0x1c
    float      dispersionStrength; // 0x20
    float      microBlurPx;        // 0x24
    float      lumaBoost;          // 0x28
    float      saturationBoost;    // 0x2c
    float      rimGlowStrength;    // 0x30
    float      rimShadeStrength;   // 0x34
    float      backdropZoom;       // 0x38
    float      shapeKind;          // 0x3c
    float      styleKind;          // 0x40
    float      isDark;             // 0x44
    float      opacity;            // 0x48
    float      pad0;               // 0x4c
    CC27Float4 tintColor;          // 0x50
} CC27GlassUniforms;

typedef enum CC27RouteKind : uint8_t {
    CC27RoutePreset = 0,
    CC27RouteCustomSlot = 1,
} CC27RouteKind;

typedef struct CC27ResolvedRoute {
    CC27RouteKind  kind;
    CC27GlassStyle style;
    CC27GlassShape shape;
    uint8_t        slotIndex;
    bool           dark;
    bool           engineEnabled;
    CC27PerfTier   perfTier;
    float          refractionMul;
    float          dispersionMul;
    float          rimGlowMul;
    float          rimShadeMul;
    float          clarityBoost;
} CC27ResolvedRoute;

typedef struct CC27RendererLayout {
    ptrdiff_t filterAtomOffset;
    ptrdiff_t sourceTextureOffset;
    ptrdiff_t destinationTextureOffset;
    ptrdiff_t contextDestinationOffset;
    ptrdiff_t commandBufferOffset;
} CC27RendererLayout;

typedef bool (*CC27LookupRouteFn)(uint32_t atom, CC27ResolvedRoute *out);
typedef void (*CC27Render13Fn)(void *, void *, uintptr_t, void *, float, void *, float, uintptr_t, uintptr_t, uintptr_t, uintptr_t);
typedef void (*CC27Render14Fn)(void *, void *, uintptr_t, void *, float, void *, float, double, uintptr_t, uintptr_t, uintptr_t);
typedef void (*CC27StopEncodersFn)(void *);
typedef void (*CC27LogFn)(const char *);

typedef struct CC27RendererBindings {
    CC27RendererLayout layout;
    CC27LookupRouteFn  lookupRoute;
    CC27Render13Fn     previousRender13;
    CC27Render14Fn     previousRender14;
    CC27StopEncodersFn stopEncoders;
    CC27LogFn          logMessage;
} CC27RendererBindings;

CC27RendererLayout CC27RenderLayoutForOS(unsigned major, ptrdiff_t commandBufferOffset);
bool CC27RenderConfigure(const CC27RendererBindings *bindings);
bool CC27RenderEnsureLibrary(id<MTLDevice> device);
id<MTLRenderPipelineState> CC27RenderPipeline(id<MTLDevice> device, MTLPixelFormat format);

void CC27Render13(void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
                  void *surface, float scale, uintptr_t flags, uintptr_t a, uintptr_t b, uintptr_t c);
void CC27Render14(void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
                  void *surface, float scale, double d2, uintptr_t a, uintptr_t b, uintptr_t c);

#ifdef __cplusplus
}
#endif
