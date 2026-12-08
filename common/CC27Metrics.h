#pragma once

#include <stdint.h>
#include <stddef.h>
#include <math.h>

#define CC27_VERSION_STRING        "1.0.1"
#define CC27_PREFS_DOMAIN          "com.ning.ios27controlcenter"
#define CC27_NOTIFY_PREFS_CHANGED  "com.ning.ios27controlcenter.prefsChanged"
#define CC27_NOTIFY_RESET_LAYOUT   "com.ning.ios27controlcenter.resetLayout"
#define CC27_LAYOUT_STATE_PATH     "/var/mobile/Library/Preferences/com.ning.ios27controlcenter.layout.plist"
#define CC27_PREFS_PLIST_FALLBACK  "/var/mobile/Library/Preferences/com.ning.ios27controlcenter.plist"

// ============================================================================
// iOS 27.3 (24C5058a / iPhone16,2) Exact Disassembled Control Center Physics
// ============================================================================

// CCUIFluidPagingSettings -setDefaultValues (@ 0x229d25900)
static constexpr double kCC27ScrollDamping                  = 0.70;
static constexpr double kCC27ScrollResponse                 = 0.40;
static constexpr double kCC27ScrollTrackingDamping          = 1.00;
static constexpr double kCC27ScrollTrackingResponse         = 0.10;
static constexpr double kCC27ScrollSettlingDamping          = 0.80;
static constexpr double kCC27ScrollSettlingResponse         = 0.50;
static constexpr double kCC27StretchDamping                 = 0.75;
static constexpr double kCC27StretchResponse                = 0.35;
static constexpr double kCC27VelocityForMaxStretch          = 1000.0;
static constexpr double kCC27MaxPageStretchScale            = 0.03;
static constexpr double kCC27MaxModuleStretchScale          = 0.05;
static constexpr double kCC27MaxModuleSpreadDistance        = 5.0;

// CCUIControlResizingSettings -setDefaultValues (@ 0x229d2737c) & SBHIconResizingSettings
static constexpr double kCC27OversizeRubberbandRange        = 24.0;
static constexpr double kCC27UndersizeRubberbandRange       = 16.0;
static constexpr double kCC27ResizeHapticIntensity          = 0.95;
static constexpr double kCC27ResizeHandleArcWidth           = 4.0;   // crisp visual stroke matching 27.3 handle
static constexpr double kCC27ResizeHandleHitSize            = 44.0;

// CCUIEditingSettings -setDefaultValues (@ 0x229d076f8)
static constexpr double kCC27EditingPulsingBorderWidth      = 1.75;
static constexpr double kCC27EditingPulsingFadeDuration     = 0.30;
static constexpr double kCC27EditingPulsingDuration         = 0.70;
static constexpr double kCC27EditingPulsingMinAlpha         = 0.08;
static constexpr double kCC27EditingPulsingMaxAlpha         = 0.28;

// Grid geometry (iOS 27.3 Portrait 4x8)
static constexpr uint8_t kCC27GridCols                      = 4;
static constexpr uint8_t kCC27GridRows                      = 8;
static constexpr double  kCC27GridSideMargin                = 24.0;
static constexpr double  kCC27GridRightRailReserve          = 32.0;  // clean gutter for right page rail
static constexpr double  kCC27GridSpacing                   = 14.0;

// Pure geometry helpers
static inline double CC27ComputeCellSize(double containerWidth, double containerHeight,
                                         double topInset, double bottomInset) {
    double usableW = containerWidth - kCC27GridSideMargin - kCC27GridRightRailReserve;
    double cellByW = (usableW - kCC27GridSpacing * (kCC27GridCols - 1)) / (double)kCC27GridCols;
    double usableH = containerHeight - topInset - bottomInset;
    double cellByH = (usableH - kCC27GridSpacing * (kCC27GridRows - 1)) / (double)kCC27GridRows;
    double cell = (cellByW < cellByH) ? cellByW : cellByH;
    if (cell < 52.0) cell = 52.0;
    if (cell > 82.0) cell = 82.0;
    return floor(cell * 2.0) * 0.5;
}

static inline double CC27CornerRadiusForTile(double width, double height, uint8_t cols, uint8_t rows) {
    double minSide = (width < height) ? width : height;
    if (cols == 1 && rows == 1) {
        return minSide * 0.5; // 1x1 true circle (iOS 27.3 signature circular control)
    }
    if (cols == 1 || rows == 1) {
        return minSide * 0.5; // 2x1 / 1x2 / 4x1 true capsule pill
    }
    if (cols >= 4 && rows >= 4) {
        return 34.0;          // 4x4 full media / large card
    }
    return fmin(minSide * 0.24, 30.0); // 2x2 / 4x2 / 2x4 rounded square
}

static inline double CC27RubberbandOffset(double overflow, double range) {
    if (range <= 0.0 || overflow == 0.0) return 0.0;
    double sign = (overflow < 0.0) ? -1.0 : 1.0;
    double x = fabs(overflow);
    // Apple standard asymptotic rubber-band curve: (c * x * d) / (d + c * x)
    constexpr double c = 0.55;
    return sign * ((c * x * range) / (range + c * x));
}
