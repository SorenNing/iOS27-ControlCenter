#include <metal_stdlib>
using namespace metal;

// ============================================================================
// iOS27-ControlCenter (CC27) Single-Pass Liquid Glass Metal Shader (v0.1.1)
// Tuned directly from iOS 27.3 QuartzCore CASDFGlass* + DesignLibrary optical
// parameters for 120Hz zero-lag, low-heat execution across 20+ CC tiles:
//   - Zero extra Gaussian render passes & zero scratch blit passes
//   - Zero offscreen shadow passes (analytic DarkSpecular contact shade)
//   - Analytic continuous squircle / circular capsule SDF in output tile space
//   - Centered source-to-output UV mapping (eliminates padding/edge flicker)
//   - Edge-only optical lens refraction & chromatic dispersion (1-tap interior)
//   - Rec.709 adaptive luma_boost + vibrancy lift + dark-floor/white-cap guard
// ============================================================================

struct CC27GlassUniforms {
    float2 resolution;          // 0x00 source texture dimensions in px
    float2 outputResolution;    // 0x08 destination texture dimensions in px
    float  radiusPx;            // 0x10 corner radius in px (Squircle)
    float  bezelWidthPx;        // 0x14 optical refraction bezel width in px
    float  glassThickness;      // 0x18 lens edge curvature height (27.3 default 20)
    float  refractionScale;     // 0x1c edge displacement multiplier
    float  dispersionStrength;  // 0x20 0=off (Eco), >0=rim-only 3-tap RGB prism split
    float  microBlurPx;         // 0x24 single-pass 4-tap micro-frost radius in px (0=off)
    float  lumaBoost;           // 0x28 Rec.709 adaptive clarity / frost lift (0..1)
    float  saturationBoost;     // 0x2c wallpaper vibrancy lift (1.0..1.5)
    float  rimGlowStrength;     // 0x30 dual-lobe grazing Fresnel highlight gain
    float  rimShadeStrength;    // 0x34 DarkSpecular contour + outer contact shadow gain
    float  backdropZoom;        // 0x38 subtle lens magnification (default 1.02)
    float  shapeKind;           // 0x3c 0=Squircle, 1=Capsule, 2=Circle
    float  styleKind;           // 0x40 0=Frost, 1=Clear, 2=Subdued, 3=Gallery
    float  isDark;              // 0x44 0.0=Light, 1.0=Dark
    float  opacity;             // 0x48 layer opacity (0..1)
    float  pad0;                // 0x4c alignment pad
    float4 tintColor;           // 0x50 RGBA tint color (non-premultiplied)
};

// Analytic continuous squircle / capsule / circle SDF with exact smooth outward normal
static inline float cc27EvalSDF(float2 p, float2 halfSize, float radiusPx, float shapeKind, thread float2 &outNormal) {
    float shortest = min(halfSize.x, halfSize.y) * 2.0;
    if (shapeKind > 1.5) {
        float R = min(halfSize.x, halfSize.y);
        float len = length(p);
        outNormal = (len > 0.0005) ? (p / len) : float2(0.0, -1.0);
        return len - R;
    }
    if (shapeKind > 0.5) {
        float R = shortest * 0.5;
        float2 core = max(halfSize - float2(R), float2(0.0));
        float2 q = abs(p) - core;
        float sd = length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - R;
        float2 delta = p - clamp(p, -core, core);
        float dLen = length(delta);
        if (dLen > 0.0005) {
            outNormal = delta / dLen;
        } else {
            outNormal = (q.x > q.y) ? float2(p.x >= 0.0 ? 1.0 : -1.0, 0.0)
                                    : float2(0.0, p.y >= 0.0 ? 1.0 : -1.0);
        }
        return sd;
    }

    float R = clamp(radiusPx, 1.0, shortest * 0.5);
    float2 core = max(halfSize - float2(R), float2(0.0));
    float2 q = abs(p) - core;
    float2 qPos = max(q, float2(0.0));
    float sdCirc = length(qPos) + min(max(q.x, q.y), 0.0) - R;

    float sd = sdCirc;
    if (q.x > 0.0 && q.y > 0.0) {
        float2 uq = qPos / max(R, 1.0);
        float pNorm = pow(pow(uq.x, 3.8) + pow(uq.y, 3.8), 1.0 / 3.8);
        float sdSuper = (pNorm - 1.0) * R;
        sd = mix(sdCirc, sdSuper, 0.32);
    }

    float2 delta = p - clamp(p, -core, core);
    float dLen = length(delta);
    if (dLen > 0.0005) {
        outNormal = delta / dLen;
    } else {
        outNormal = (q.x > q.y) ? float2(p.x >= 0.0 ? 1.0 : -1.0, 0.0)
                                : float2(0.0, p.y >= 0.0 ? 1.0 : -1.0);
    }
    return sd;
}

static inline float cc27LensProfile(float distFromEdge, float bezelPx, float thickness) {
    float effHeight = clamp(thickness, 2.0, max(bezelPx, 2.0));
    float t = saturate(distFromEdge / effHeight);
    float sphere = 1.0 - sqrt(t * (2.0 - t));
    float cubic = (1.0 - t) * (1.0 - t) * (1.0 - t);
    return mix(sphere, cubic, 0.25);
}

static inline float2 cc27SampleUV(float2 srcPx, float2 srcSize, float zoomVal, float2 dispPx) {
    float2 invSrc = float2(1.0) / max(srcSize, float2(1.0));
    float2 uv = (srcPx + dispPx) * invSrc;
    float zoom = clamp(zoomVal, 0.5, 2.0);
    uv = float2(0.5) + (uv - float2(0.5)) / zoom;
    return clamp(uv, float2(0.001), float2(0.999));
}

static inline float4 cc27SampleBackdrop(texture2d<float, access::sample> src,
                                        sampler s,
                                        float2 uv,
                                        float2 invSrc,
                                        float microBlurPx) {
    float4 c = src.sample(s, uv);
    if (microBlurPx <= 0.25) {
        return c;
    }
    float2 d1 = float2(0.85, 0.52) * microBlurPx * invSrc;
    float2 d2 = float2(-0.52, 0.85) * microBlurPx * invSrc;
    float4 acc = c * 0.28;
    acc += src.sample(s, clamp(uv + d1, float2(0.001), float2(0.999))) * 0.18;
    acc += src.sample(s, clamp(uv - d1, float2(0.001), float2(0.999))) * 0.18;
    acc += src.sample(s, clamp(uv + d2, float2(0.001), float2(0.999))) * 0.18;
    acc += src.sample(s, clamp(uv - d2, float2(0.001), float2(0.999))) * 0.18;
    return acc;
}

static inline float cc27SpecularRim(float distFromEdge,
                                    float bezelPx,
                                    float2 normal,
                                    float strength,
                                    float isDark,
                                    float styleKind) {
    if (strength <= 0.001) return 0.0;
    float ringWidth = clamp(bezelPx * 0.24, 1.4, 3.6);
    float outerAA = saturate(distFromEdge + 0.55);
    float innerAA = saturate((ringWidth - distFromEdge) + 0.55);
    float ring = outerAA * innerAA * pow(1.0 - saturate(distFromEdge / ringWidth), 1.35);
    if (ring <= 0.0001) return 0.0;

    float2 lightKey  = float2(0.70710678, -0.70710678);
    float2 lightFill = float2(-0.70710678, 0.70710678);
    float keyLobe  = pow(saturate((dot(lightKey, normal) + 0.15) / 1.15), 1.6);
    float fillLobe = pow(saturate((dot(lightFill, normal) + 0.08) / 1.08), 1.9) * 0.52;
    float ambient  = 0.16;
    float dirFactor = saturate(max(keyLobe, fillLobe) + ambient);

    float styleMul = (styleKind > 0.5 && styleKind < 1.5) ? 1.18
                   : ((styleKind > 1.5 && styleKind < 2.5) ? 0.72 : 1.0);
    float darkMul = mix(1.0, 1.16, isDark);
    float h = ring * dirFactor * strength * 0.52 * styleMul * darkMul;
    return min(h / (1.0 + h * 0.55), 0.48);
}

static inline float cc27DarkContourAndShadow(float sd, float2 normal, float strength, float isDark) {
    if (strength <= 0.001) return 0.0;
    float bottomWeight = saturate(normal.y * 0.65 + 0.55);
    float outerFalloff = saturate(1.0 - abs(sd - 0.85) / 1.55) * step(-0.25, sd);
    float shadow = outerFalloff * mix(0.14 + 0.16 * bottomWeight, 0.10 + 0.24 * bottomWeight, isDark);

    if (sd < 0.0) {
        float depth = -sd;
        float sidePower = pow(abs(normal.x), 3.0) * 0.65 + saturate(normal.y) * 0.55;
        float innerBand = exp(-(depth * depth) / 96.0);
        shadow += innerBand * sidePower * mix(0.055, 0.085, isDark);
    }
    return saturate(shadow * strength);
}

static inline float4 cc27RenderPixel(texture2d<float, access::sample> src,
                                     constant CC27GlassUniforms &u,
                                     float2 outPos,
                                     float2 outSize,
                                     float2 srcSize) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 invSrc = float2(1.0) / max(srcSize, float2(1.0));
    // Center-aligned 1:1 pixel mapping between source and destination surfaces
    float2 srcPx = outPos + (srcSize - outSize) * 0.5;
    float2 localUV = clamp(srcPx * invSrc, float2(0.001), float2(0.999));

    // Evaluate SDF strictly in destination tile coordinate space so bevel & rim stay 100% centered
    float2 halfSize = outSize * 0.5;
    float2 p = outPos - halfSize;

    float2 normal = float2(0.0, -1.0);
    float sd = cc27EvalSDF(p, halfSize, u.radiusPx, u.shapeKind, normal);

    if (sd > 2.4) {
        return src.sample(s, localUV);
    }

    float edgeAlpha = saturate(0.5 - sd);
    float rimShade = cc27DarkContourAndShadow(sd, normal, u.rimShadeStrength, u.isDark);

    if (edgeAlpha <= 0.001) {
        float4 passBg = src.sample(s, localUV);
        return float4(passBg.rgb * (1.0 - rimShade * u.opacity), passBg.a);
    }

    float distFromEdge = max(0.0, -sd);
    float bezel = max(u.bezelWidthPx, 2.0);
    float lensCurve = (distFromEdge < bezel)
        ? cc27LensProfile(distFromEdge, bezel, u.glassThickness)
        : 0.0;

    float2 dispPx = -normal * (lensCurve * bezel * 0.34 * u.refractionScale * edgeAlpha);
    float2 refractedUV = cc27SampleUV(srcPx, srcSize, u.backdropZoom, dispPx);
    float4 bg = cc27SampleBackdrop(src, s, refractedUV, invSrc, u.microBlurPx);

    float dispersion = clamp(u.dispersionStrength, 0.0, 5.0);
    if (dispersion > 0.001 && lensCurve > 0.03) {
        float2 splitPx = normal * (dispersion * lensCurve * 2.2 * edgeAlpha);
        float2 uvR = cc27SampleUV(srcPx, srcSize, u.backdropZoom, dispPx + splitPx);
        float2 uvB = cc27SampleUV(srcPx, srcSize, u.backdropZoom, dispPx - splitPx);
        bg.r = src.sample(s, uvR).r;
        bg.b = src.sample(s, uvB).b;
    }

    float luma = dot(bg.rgb, float3(0.2126, 0.7152, 0.0722));
    float3 satRgb = mix(float3(luma), bg.rgb, clamp(u.saturationBoost, 0.8, 1.6));

    float darkFloor = mix(0.08, 0.12, u.isDark);
    float whiteCap  = mix(0.92, 0.80, u.isDark);
    float lift = clamp(u.lumaBoost, 0.0, 1.0);
    float3 glassRgb = satRgb;
    if (u.isDark > 0.5) {
        glassRgb = mix(glassRgb, glassRgb * 0.78 + float3(darkFloor), 0.32 + lift * 0.28);
    } else {
        float shadowLift = saturate((0.45 - luma) * 1.4) * lift * 0.24;
        glassRgb = glassRgb + float3(shadowLift);
    }
    glassRgb = min(glassRgb, float3(whiteCap));

    glassRgb = mix(glassRgb, u.tintColor.rgb, saturate(u.tintColor.a));

    glassRgb *= (1.0 - rimShade * 0.72);
    float spec = cc27SpecularRim(distFromEdge, bezel, normal, u.rimGlowStrength, u.isDark, u.styleKind);
    float3 specTint = mix(float3(1.0), float3(0.94, 0.97, 1.0), u.isDark);
    glassRgb = saturate(glassRgb + specTint * spec);

    float edgeBleed = exp(-(distFromEdge * distFromEdge) / max(bezel * bezel * 0.14, 4.0)) * 0.045 * u.rimGlowStrength;
    glassRgb = saturate(glassRgb + float3(edgeBleed));

    float4 origBg = src.sample(s, localUV);
    float blend = edgeAlpha * saturate(u.opacity);
    float3 finalRgb = mix(origBg.rgb * (1.0 - rimShade * saturate(u.opacity)), glassRgb, blend);
    return float4(finalRgb, max(origBg.a, blend));
}

struct CC27VertexOut {
    float4 position [[position]];
};

vertex CC27VertexOut cc27GlassVertex(uint vertexID [[vertex_id]]) {
    constexpr float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    CC27VertexOut out;
    out.position = float4(positions[vertexID], 0.0, 1.0);
    return out;
}

fragment float4 cc27GlassFragment(
    CC27VertexOut in [[stage_in]],
    texture2d<float, access::sample> src [[texture(0)]],
    constant CC27GlassUniforms &u [[buffer(0)]])
{
    uint2 srcDims(src.get_width(), src.get_height());
    if (srcDims.x == 0 || srcDims.y == 0) {
        return float4(0.0);
    }
    float2 outSize = max(u.outputResolution, float2(1.0));
    float2 srcSize = float2(srcDims);
    return cc27RenderPixel(src, u, in.position.xy, outSize, srcSize);
}
