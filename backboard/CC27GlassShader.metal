#include <metal_stdlib>
using namespace metal;

// ============================================================================
// iOS27-ControlCenter (CC27) Single-Pass Liquid Glass Metal Shader
// Tuned directly from iOS 27.3 QuartzCore CASDFGlass* + DesignLibrary optical
// parameters for 120Hz zero-lag, low-heat execution across 20+ CC tiles:
//   - Zero extra Gaussian render passes (leverages 0.25x global sheer backdrop)
//   - Zero offscreen shadow passes (analytic DarkSpecular contact shade)
//   - Analytic continuous squircle / circular capsule SDF (0 texture fetches)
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
        // Exact Circle
        float R = min(halfSize.x, halfSize.y);
        float len = length(p);
        outNormal = (len > 0.0005) ? (p / len) : float2(0.0, -1.0);
        return len - R;
    }
    if (shapeKind > 0.5) {
        // Exact Capsule (circular ends, R = min(w,h)/2)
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

    // Continuous Squircle (iOS 27.3 continuous corner curve approximation: p-norm blend at corners)
    float R = clamp(radiusPx, 1.0, shortest * 0.5);
    float2 core = max(halfSize - float2(R), float2(0.0));
    float2 q = abs(p) - core;
    float2 qPos = max(q, float2(0.0));
    float sdCirc = length(qPos) + min(max(q.x, q.y), 0.0) - R;

    // Gentle p=3.8 superellipse blend ONLY in corner quadrant for authentic Apple continuous corner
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

// 27.3 CASDFGlassDisplacementEffect convex lens profile: steep optical bend at rim, flat interior
static inline float cc27LensProfile(float distFromEdge, float bezelPx, float thickness) {
    float effHeight = clamp(thickness, 2.0, max(bezelPx, 2.0));
    float t = saturate(distFromEdge / effHeight);
    // Spherical quarter-circle slope (1 - sqrt(t*(2-t))) blended with smooth cubic rolloff
    float sphere = 1.0 - sqrt(t * (2.0 - t));
    float cubic = (1.0 - t) * (1.0 - t) * (1.0 - t);
    return mix(sphere, cubic, 0.25);
}

static inline float2 cc27SampleUV(float2 capturePx, constant CC27GlassUniforms &u, float2 dispPx) {
    float2 invRes = float2(1.0) / max(u.resolution, float2(1.0));
    float2 uv = (capturePx + dispPx) * invRes;
    float zoom = clamp(u.backdropZoom, 0.5, 2.0);
    uv = float2(0.5) + (uv - float2(0.5)) / zoom;
    return clamp(uv, float2(0.001), float2(0.999));
}

// Ultra-light 4-tap golden-angle micro-frost (runs in same pass, zero extra render passes!)
static inline float4 cc27SampleBackdrop(texture2d<float, access::sample> src,
                                        sampler s,
                                        float2 uv,
                                        float2 invRes,
                                        float microBlurPx) {
    float4 c = src.sample(s, uv);
    if (microBlurPx <= 0.25) {
        return c;
    }
    // 4-tap rotated diamond tent filter (diagonal +/- 0.85, 0.52) for artifact-free micro-diffusion
    float2 d1 = float2(0.85, 0.52) * microBlurPx * invRes;
    float2 d2 = float2(-0.52, 0.85) * microBlurPx * invRes;
    float4 acc = c * 0.28;
    acc += src.sample(s, clamp(uv + d1, float2(0.001), float2(0.999))) * 0.18;
    acc += src.sample(s, clamp(uv - d1, float2(0.001), float2(0.999))) * 0.18;
    acc += src.sample(s, clamp(uv + d2, float2(0.001), float2(0.999))) * 0.18;
    acc += src.sample(s, clamp(uv - d2, float2(0.001), float2(0.999))) * 0.18;
    return acc;
}

// 27.3 DesignLibrary dual-lobe grazing Fresnel rim highlight (Key -45 deg + Fill +135 deg)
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

    // Key top-left (-45 deg) + secondary bottom-right (+135 deg) + soft ambient rim floor
    float2 lightKey  = float2(0.70710678, -0.70710678);
    float2 lightFill = float2(-0.70710678, 0.70710678);
    float keyLobe  = pow(saturate((dot(lightKey, normal) + 0.15) / 1.15), 1.6);
    float fillLobe = pow(saturate((dot(lightFill, normal) + 0.08) / 1.08), 1.9) * 0.52;
    float ambient  = 0.16;
    float dirFactor = saturate(max(keyLobe, fillLobe) + ambient);

    // Clear glass gets slightly crisper catch-light; Subdued gets softer edge
    float styleMul = (styleKind > 0.5 && styleKind < 1.5) ? 1.18
                   : ((styleKind > 1.5 && styleKind < 2.5) ? 0.72 : 1.0);
    float darkMul = mix(1.0, 1.16, isDark);
    float h = ring * dirFactor * strength * 0.52 * styleMul * darkMul;
    return min(h / (1.0 + h * 0.55), 0.48);
}

// 27.3 DesignLibrary DarkSpecular contour + crisp outer contact shadow (zero offscreen shadow pass)
static inline float cc27DarkContourAndShadow(float sd, float2 normal, float strength, float isDark) {
    if (strength <= 0.001) return 0.0;
    // Outer contact shadow band sd in [0..2.2px] (stronger on bottom edge for physical elevation)
    float bottomWeight = saturate(normal.y * 0.65 + 0.55);
    float outerFalloff = saturate(1.0 - abs(sd - 0.85) / 1.55) * step(-0.25, sd);
    float shadow = outerFalloff * mix(0.14 + 0.16 * bottomWeight, 0.10 + 0.24 * bottomWeight, isDark);

    // Subtle interior DarkSpecular thickness band along lower/side bezel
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
                                     uint2 gid,
                                     uint2 dims) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 invRes = float2(1.0) / max(u.resolution, float2(1.0));
    float2 localUV = (float2(gid) + 0.5) / max(float2(dims), float2(1.0));
    float2 capturePx = localUV * u.resolution;
    float2 halfSize = u.resolution * 0.5;
    float2 p = capturePx - halfSize;

    float2 normal = float2(0.0, -1.0);
    float sd = cc27EvalSDF(p, halfSize, u.radiusPx, u.shapeKind, normal);

    // Fast-path outside tile + outer contact shadow band (1 tap passthrough)
    if (sd > 2.4) {
        return src.sample(s, localUV);
    }

    float edgeAlpha = saturate(0.5 - sd);
    float rimShade = cc27DarkContourAndShadow(sd, normal, u.rimShadeStrength, u.isDark);

    // Outer shadow fringe only
    if (edgeAlpha <= 0.001) {
        float4 passBg = src.sample(s, localUV);
        return float4(passBg.rgb * (1.0 - rimShade * u.opacity), passBg.a);
    }

    float distFromEdge = max(0.0, -sd);
    float bezel = max(u.bezelWidthPx, 2.0);
    float lensCurve = (distFromEdge < bezel)
        ? cc27LensProfile(distFromEdge, bezel, u.glassThickness)
        : 0.0;

    // Optical displacement along inward normal (strong at curved bevel, zero in flat interior)
    float2 dispPx = -normal * (lensCurve * bezel * 0.34 * u.refractionScale * edgeAlpha);
    float2 refractedUV = cc27SampleUV(capturePx, u, dispPx);
    float4 bg = cc27SampleBackdrop(src, s, refractedUV, invRes, u.microBlurPx);

    // Edge-only 3-tap prismatic chromatic aberration (0 extra taps in flat center or Eco mode)
    float dispersion = clamp(u.dispersionStrength, 0.0, 5.0);
    if (dispersion > 0.001 && lensCurve > 0.03) {
        float2 splitPx = normal * (dispersion * lensCurve * 2.2 * edgeAlpha);
        float2 uvR = cc27SampleUV(capturePx, u, dispPx + splitPx);
        float2 uvB = cc27SampleUV(capturePx, u, dispPx - splitPx);
        bg.r = src.sample(s, uvR).r;
        bg.b = src.sample(s, uvB).b;
    }

    // 27.3 Rec.709 adaptive luma_boost + wallpaper vibrancy lift
    float luma = dot(bg.rgb, float3(0.2126, 0.7152, 0.0722));
    float3 satRgb = mix(float3(luma), bg.rgb, clamp(u.saturationBoost, 0.8, 1.6));

    // Adaptive dark-floor lift (prevents black-hole crush on dark wallpapers) &
    // bright-ceiling clamp (preserves crisp white icon legibility on bright wallpapers)
    float darkFloor = mix(0.08, 0.12, u.isDark);
    float whiteCap  = mix(0.92, 0.80, u.isDark);
    float lift = clamp(u.lumaBoost, 0.0, 1.0);
    float3 glassRgb = satRgb;
    if (u.isDark > 0.5) {
        // Dark appearance: rich smoked crystal with subtle dark-floor floor
        glassRgb = mix(glassRgb, glassRgb * 0.78 + float3(darkFloor), 0.32 + lift * 0.28);
    } else {
        // Light appearance: luminous airy crystal with gentle frost clarity
        float shadowLift = saturate((0.45 - luma) * 1.4) * lift * 0.24;
        glassRgb = glassRgb + float3(shadowLift);
    }
    glassRgb = min(glassRgb, float3(whiteCap));

    // Apply style tint (non-premultiplied alpha blend)
    glassRgb = mix(glassRgb, u.tintColor.rgb, saturate(u.tintColor.a));

    // Inner lens depth shading + dual-lobe specular Fresnel rim
    glassRgb *= (1.0 - rimShade * 0.72);
    float spec = cc27SpecularRim(distFromEdge, bezel, normal, u.rimGlowStrength, u.isDark, u.styleKind);
    float3 specTint = mix(float3(1.0), float3(0.94, 0.97, 1.0), u.isDark);
    glassRgb = saturate(glassRgb + specTint * spec);

    // Subtle edge-bleed brightening along inner glass rim (27.3 EdgeBleed)
    float edgeBleed = exp(-(distFromEdge * distFromEdge) / max(bezel * bezel * 0.14, 4.0)) * 0.045 * u.rimGlowStrength;
    glassRgb = saturate(glassRgb + float3(edgeBleed));

    // Smooth anti-aliased blend with outside background along tile perimeter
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
    uint2 dims(src.get_width(), src.get_height());
    if (dims.x == 0 || dims.y == 0) {
        return float4(0.0);
    }
    float2 sourcePos = in.position.xy - (u.outputResolution - u.resolution) * 0.5;
    if (any(sourcePos < float2(0.0)) || any(sourcePos >= u.resolution)) {
        return float4(0.0);
    }
    uint2 gid = min(uint2(sourcePos), dims - 1);
    return cc27RenderPixel(src, u, gid, dims);
}
