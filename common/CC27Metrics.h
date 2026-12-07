#pragma once
#include <math.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ============================================================================
// Verified iOS 27.3 (24C5058a / iPhone16,2) Control Center Disassembled Metrics
// Extracted directly from ControlCenterUI, ControlCenterUIKit, SpringBoardHome,
// CoreMaterial, and QuartzCore in iPhone16,2_27.3_24C5058a_Restore.ipsw.
// ============================================================================

// 1. CCUIFluidPagingSettings (-setDefaultValues @ 0x229d25900)
static const double kCC27ScrollDamping                 = 0.70;
static const double kCC27ScrollResponse                = 0.40;
static const double kCC27ScrollTrackingDamping         = 1.00;
static const double kCC27ScrollTrackingResponse        = 0.10;
static const double kCC27SettlingDamping               = 0.80;
static const double kCC27SettlingResponse              = 0.50;
static const double kCC27SettlingRetargetImpulse       = 0.04;
static const double kCC27StretchDamping                = 0.75;
static const double kCC27StretchResponse               = 0.35;
static const double kCC27VelocityForMaxStretch         = 1000.0;
static const double kCC27MaxPageStretchScale           = 0.03;
static const double kCC27MaxModuleStretchScale         = 0.05;
static const double kCC27StretchQuantum                = 0.01;
static const double kCC27MaxModuleSpreadDistance       = 5.0;

// 2. CCUIControlResizingSettings (-setDefaultValues @ 0x229d2737c) & SBHIconResizingSettings
static const double kCC27LabelCrossblurRadius          = 6.0;
static const double kCC27BlurPocketWidth               = 45.0;
static const double kCC27BlurPocketFadeDuration        = 0.30;
static const double kCC27OversizeRubberbandRange       = 24.0;
static const double kCC27UndersizeRubberbandRange      = 16.0;
static const double kCC27ResizeHapticIntensity         = 0.95;
static const double kCC27ResizeHandleLineWidth         = 13.0;

// 3. CCUIEditingSettings (-setDefaultValues @ 0x229d076f8)
static const double kCC27EditPulsingBorderWidth        = 3.0;
static const double kCC27EditPulsingBorderFadeDuration = 0.30;
static const double kCC27EditPulsingBorderPulseDuration = 0.70;
static const double kCC27EditPulsingBorderMinAlpha     = 0.08;
static const double kCC27EditPulsingBorderMaxAlpha     = 0.85;

// 4. CoreMaterial modulesBackgroundSheer.descendantrecipe & modulesBackground.materialrecipe
static const double kCC27BgSheerBackdropScale          = 0.25;
static const double kCC27BgSheerBlurRadius             = 10.0;
static const double kCC27BgSheerSaturation             = 1.45;
static const double kCC27BgSheerZoom                   = 0.01;
static const double kCC27BgSheerTintR                  = 0.518;
static const double kCC27BgSheerTintG                  = 0.545;
static const double kCC27BgSheerTintB                  = 0.584;
static const double kCC27BgSheerTintAlpha              = 0.06;
static const double kCC27FeatherBlurRadius             = 3.0;

// 5. QuartzCore CASDFGlassHighlightEffect / CASDFGlassDisplacementEffect defaults
static const float  kCC27SDFDefaultHeightPt            = 20.0f;
static const float  kCC27SDFDefaultCurvature           = 1.0f;
static const float  kCC27SDFDefaultHighlightAmount     = 0.50f;
static const float  kCC27SliderFillBodyInsetPt         = 2.0f / 3.0f;

// 6. 4-column free-grid geometry & supported tile sizes
#define CC27_GRID_COLUMNS    4u
#define CC27_GRID_MAX_ROWS   8u
#define CC27_MAX_PAGES       6u

typedef struct CC27GridSize {
    uint8_t cols;
    uint8_t rows;
} CC27GridSize;

typedef struct CC27GridRect {
    uint8_t col;
    uint8_t row;
    uint8_t cols;
    uint8_t rows;
} CC27GridRect;

// Pure geometry helpers (shared between SpringBoard frontend and host C++ tests)
static inline bool CC27IsSupportedTileSize(uint8_t cols, uint8_t rows) {
    if (cols == 1 && rows == 1) return true; // 1x1 circular button
    if (cols == 2 && rows == 1) return true; // 2x1 pill strip (Focus / Home / Quick control)
    if (cols == 1 && rows == 2) return true; // 1x2 vertical slider (Brightness / Volume)
    if (cols == 2 && rows == 2) return true; // 2x2 square platter (Connectivity / Media)
    if (cols == 4 && rows == 2) return true; // 4x2 wide platter (Expanded Media / Connectivity)
    if (cols == 2 && rows == 4) return true; // 2x4 tall platter
    return false;
}

static inline bool CC27IsPillOrCircleShape(uint8_t cols, uint8_t rows) {
    return (cols == 1 || rows == 1);
}

static inline double CC27TileCornerRadiusPt(double widthPt, double heightPt, uint8_t cols, uint8_t rows) {
    double shortSide = fmin(widthPt, heightPt);
    if (shortSide <= 0.0) return 0.0;
    if (CC27IsPillOrCircleShape(cols, rows)) {
        return shortSide * 0.5;
    }
    // 27.3 continuous squircle radius for >=2x2 modules (~22% of module unit or ~30pt on 393pt width)
    double r = fmin(shortSide * 0.24, 34.0);
    return fmax(r, 18.0);
}

static inline double CC27VelocityStretchScale(double velocityPtsPerSec, bool isModule) {
    double v = fabs(velocityPtsPerSec);
    double norm = fmin(v / kCC27VelocityForMaxStretch, 1.0);
    // Quantize to kCC27StretchQuantum (0.01) exactly like 27.3 CCUIFluidPagingSettings
    double q = floor(norm / kCC27StretchQuantum + 0.5) * kCC27StretchQuantum;
    double maxMag = isModule ? kCC27MaxModuleStretchScale : kCC27MaxPageStretchScale;
    return 1.0 + q * maxMag;
}

static inline double CC27VelocityModuleSpreadPt(double velocityPtsPerSec) {
    double v = fabs(velocityPtsPerSec);
    double norm = fmin(v / kCC27VelocityForMaxStretch, 1.0);
    double q = floor(norm / kCC27StretchQuantum + 0.5) * kCC27StretchQuantum;
    return q * kCC27MaxModuleSpreadDistance;
}

static inline double CC27RubberbandOffset(double delta, double range) {
    if (range <= 0.0) return 0.0;
    double sign = (delta < 0.0) ? -1.0 : 1.0;
    double ad = fabs(delta);
    // Standard Apple asymptotic rubberband curve: (1 - 1/(ad*0.55/range + 1)) * range
    return sign * (1.0 - (1.0 / ((ad * 0.55 / range) + 1.0))) * range;
}

static inline bool CC27GridRectsOverlap(CC27GridRect a, CC27GridRect b) {
    if (a.col + a.cols <= b.col || b.col + b.cols <= a.col) return false;
    if (a.row + a.rows <= b.row || b.row + b.rows <= a.row) return false;
    return true;
}

static inline bool CC27GridRectFits(CC27GridRect r) {
    if (r.cols == 0 || r.rows == 0) return false;
    if (!CC27IsSupportedTileSize(r.cols, r.rows)) return false;
    if ((uint32_t)r.col + (uint32_t)r.cols > CC27_GRID_COLUMNS) return false;
    if ((uint32_t)r.row + (uint32_t)r.rows > CC27_GRID_MAX_ROWS) return false;
    return true;
}

#ifdef __cplusplus
}
#endif
