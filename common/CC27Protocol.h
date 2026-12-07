#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Package identity and versioning
#define CC27_VERSION_STRING        "0.1.0"
#define CC27_BUNDLE_ID             "com.ning.ios27controlcenter"
#define CC27_PREFS_DOMAIN          "com.ning.ios27controlcenter"
#define CC27_FILTER_PREFIX         "com.ning.cc27."

// Darwin notifications & status slot
#define CC27_NOTIFY_PREFS_CHANGED  "com.ning.ios27controlcenter/PrefsChanged"
#define CC27_NOTIFY_PARAMS_RELOAD  "com.ning.ios27controlcenter/ParamsReloaded"
#define CC27_NOTIFY_SAFE_MODE      "com.ning.ios27controlcenter/SafeMode"
#define CC27_NOTIFY_RESET_LAYOUT   "com.ning.ios27controlcenter/ResetLayout"
#define CC27_NOTIFY_RESET_GUARD    "com.ning.ios27controlcenter/ResetGuard"
#define CC27_STATUS_STATE_SLOT     "com.ning.ios27controlcenter/StatusSlot"

// Shared accessibility-container paths (RW by SpringBoard, RO/RW by backboardd)
#define CC27_PARAMS_POOL_PATH      "/var/mobile/Library/Accessibility/cc27-params-pool.bin"
#define CC27_BACKBOARD_GUARD_PATH  "/var/mobile/Library/Accessibility/cc27-backboardd-guard.bin"
#define CC27_IDENTITY_PROBE_PATH   "/var/mobile/Library/Accessibility/cc27-identity-probe.bin"
#define CC27_RENDER_STATE_PATH     "/var/mobile/Library/Accessibility/cc27-render-state.json"
#define CC27_LAYOUT_STATE_PATH     "/var/mobile/Library/Accessibility/cc27-layout.plist"
#define CC27_BACKBOARD_LOG_PATH    "/var/mobile/Library/Accessibility/cc27-backboardd.log"

// Capacities & magic constants
#define CC27_MAX_PARAM_SLOTS       16u
#define CC27_ROUTE_TABLE_CAPACITY  96u
#define CC27_PARAMS_POOL_MAGIC     0x43323750u // 'C27P'
#define CC27_GUARD_MAGIC           0x43323747u // 'C27G'
#define CC27_PROBE_MAGIC           0x43323749u // 'C27I'
#define CC27_PROTOCOL_VERSION      1u

// Status slot packing in Darwin notify_set_state(CC27_STATUS_STATE_SLOT):
// bits [0..7]:   CC27BackendStatusCode
// bits [8..15]:  CC27PerfTier
// bits [16..31]: CC27_PROTOCOL_VERSION
// bits [32..63]: backboardd pid
typedef enum CC27BackendStatusCode : uint32_t {
    CC27BackendStatusOffline  = 0,
    CC27BackendStatusReady    = 1,
    CC27BackendStatusSafeMode = 2,
    CC27BackendStatusDisabled = 3,
} CC27BackendStatusCode;

typedef enum CC27PerfTier : uint32_t {
    CC27PerfTierEco      = 0, // 0.35x backdrop, 0-tap dispersion, 0 micro-frost taps
    CC27PerfTierBalanced = 1, // 0.50x backdrop, rim-only 3-tap dispersion, 4-tap micro-frost (default)
    CC27PerfTierHigh     = 2, // 0.75x backdrop, wide rim dispersion, 4-tap micro-frost
} CC27PerfTier;

// Maps 1:1 to iOS 27.3 UIView(ControlCenterUI) glass variants
typedef enum CC27GlassStyle : uint32_t {
    CC27GlassStyleFrost   = 0, // ccui_applyGlass
    CC27GlassStyleClear   = 1, // ccui_applyClearGlass
    CC27GlassStyleSubdued = 2, // ccui_applySubduedGlass
    CC27GlassStyleGallery = 3, // ccui_applyGalleryGlass
} CC27GlassStyle;

typedef enum CC27GlassShape : uint32_t {
    CC27GlassShapeSquircle = 0, // Continuous superellipse (2x2 / 4x2 / expanded platters)
    CC27GlassShapeCapsule  = 1, // Exact circular capsule / pill (1x1 / strips / sliders)
    CC27GlassShapeCircle   = 2, // Exact circular orb (header + / power / connectivity buttons)
} CC27GlassShape;

typedef struct CC27SlotParams {
    uint64_t sequence;            // seqlock: odd=writing, even=stable
    uint64_t generation;          // monotonic revision
    uint32_t active;              // 1 if active
    uint32_t styleKind;           // CC27GlassStyle
    uint32_t shapeKind;           // CC27GlassShape
    uint32_t ownerPid;
    float    cornerRadiusPt;      // corner radius in points (Squircle)
    float    bezelWidthPt;        // optical refraction bezel width in points
    float    glassThickness;      // optical curvature thickness (27.3 default 20.0)
    float    refractionScale;     // refraction displacement multiplier
    float    dispersionStrength;  // chromatic aberration in rim (0 = off)
    float    microBlurPt;         // in-shader single-pass micro-frost radius in pt
    float    lumaBoost;           // Rec.709 adaptive luma boost (0..1)
    float    saturationBoost;     // wallpaper vibrancy lift (1.0..1.5)
    float    rimGlowStrength;     // dual-lobe Fresnel specular gain
    float    rimShadeStrength;    // DarkSpecular contour + outer contact shadow gain
    float    backdropZoom;        // subtle lens magnification (default 1.02)
    float    reserved0;
    float    tintLight[4];        // RGBA tint in light mode
    float    tintDark[4];         // RGBA tint in dark mode
    uint64_t reservedTail[2];
} CC27SlotParams;

typedef struct CC27ParamsPoolFile {
    uint32_t       magic;
    uint32_t       version;
    uint32_t       slotCount;
    uint32_t       reserved0;
    uint64_t       reserved1[2];
    CC27SlotParams slots[CC27_MAX_PARAM_SLOTS];
} CC27ParamsPoolFile;

#ifdef __cplusplus
static_assert(sizeof(CC27SlotParams) == 128, "CC27SlotParams must be 128 bytes");
static_assert(sizeof(CC27ParamsPoolFile) == 32 + 128 * CC27_MAX_PARAM_SLOTS, "CC27ParamsPoolFile size");

static inline uint64_t CC27PackStatusSlot(CC27BackendStatusCode code, CC27PerfTier tier, uint32_t pid) {
    return ((uint64_t)(code & 0xFFu)) |
           (((uint64_t)(tier & 0xFFu)) << 8) |
           (((uint64_t)(CC27_PROTOCOL_VERSION & 0xFFFFu)) << 16) |
           (((uint64_t)pid) << 32);
}

static inline bool CC27UnpackStatusSlot(uint64_t raw, CC27BackendStatusCode *outCode,
                                        CC27PerfTier *outTier, uint32_t *outPid) {
    uint32_t ver = (uint32_t)((raw >> 16) & 0xFFFFu);
    if (ver != CC27_PROTOCOL_VERSION) return false;
    uint32_t c = (uint32_t)(raw & 0xFFu);
    uint32_t t = (uint32_t)((raw >> 8) & 0xFFu);
    if (c > CC27BackendStatusDisabled || t > CC27PerfTierHigh) return false;
    if (outCode) *outCode = (CC27BackendStatusCode)c;
    if (outTier) *outTier = (CC27PerfTier)t;
    if (outPid)  *outPid  = (uint32_t)(raw >> 32);
    return true;
}

static inline float CC27BackdropScaleForTier(CC27PerfTier tier, bool throttled) {
    if (throttled) return 0.35f;
    switch (tier) {
        case CC27PerfTierEco:      return 0.35f;
        case CC27PerfTierHigh:     return 0.75f;
        case CC27PerfTierBalanced:
        default:                   return 0.50f;
    }
}
#endif

#ifdef __cplusplus
}
#endif
