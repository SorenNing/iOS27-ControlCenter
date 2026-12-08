#pragma once

#include "CC27Metrics.h"
#include <stdint.h>
#include <string>
#include <vector>

namespace cc27 {

enum class PageKind : uint8_t {
    Favorites    = 0,
    Media        = 1,
    Connectivity = 2,
    Custom       = 3,
};

enum class TileSourceKind : uint8_t {
    NativeModule           = 0, // Real iOS CCUIContentModuleContainerViewController
    StandaloneConnectivity = 1, // Real 27.3 standalone Airplane/AirDrop/WiFi/BT/Cellular/Hotspot/VPN
    MediaCard              = 2, // Full-page / large MediaRemote Now Playing card
    SystemAction           = 3, // Native system toggle/action (DarkMode, Lock, Power, etc.)
    AppLauncher            = 4, // Quick App launcher tile
};

struct GridSize {
    uint8_t cols = 1;
    uint8_t rows = 1;

    bool operator==(const GridSize &o) const { return cols == o.cols && rows == o.rows; }
    bool operator!=(const GridSize &o) const { return !(*this == o); }
};

struct GridRect {
    uint8_t col  = 0;
    uint8_t row  = 0;
    uint8_t cols = 1;
    uint8_t rows = 1;

    bool operator==(const GridRect &o) const {
        return col == o.col && row == o.row && cols == o.cols && rows == o.rows;
    }
    bool operator!=(const GridRect &o) const { return !(*this == o); }
};

struct TileRecord {
    std::string uid;
    std::string moduleId;
    TileSourceKind sourceKind = TileSourceKind::NativeModule;
    GridRect rect;
    std::vector<GridSize> supportedSizes;
};

struct PageRecord {
    std::string pageId;
    std::string title;
    std::string symbolName;
    PageKind kind = PageKind::Custom;
    std::vector<TileRecord> tiles;
};

struct ReflowResult {
    bool ok = false;
    std::vector<TileRecord> tiles;
    std::vector<TileRecord> spilled;
};

struct ResizeSnapResult {
    GridSize snappedSize;
    double rubberbandDX = 0.0;
    double rubberbandDY = 0.0;
};

// Pure validation helpers
bool RectFitsGrid(const GridRect &r, uint8_t maxCols = kCC27GridCols, uint8_t maxRows = kCC27GridRows);
bool RectsOverlap(const GridRect &a, const GridRect &b);
bool PageHasNoOverlaps(const std::vector<TileRecord> &tiles, uint8_t maxCols = kCC27GridCols, uint8_t maxRows = kCC27GridRows);

// Default supported sizes for a given module identifier & source kind
std::vector<GridSize> DefaultSupportedSizesForModule(const std::string &moduleId, TileSourceKind kind);

// Find first open slot on a page for (cols, rows)
bool FindFirstFreeSlot(const std::vector<TileRecord> &tiles,
                       uint8_t cols,
                       uint8_t rows,
                       uint8_t &outCol,
                       uint8_t &outRow,
                       const std::string &ignoreUid = "",
                       uint8_t maxCols = kCC27GridCols,
                       uint8_t maxRows = kCC27GridRows);

// Live drag-to-reorder collision reflow:
// Locks `draggedUid` at clamped (targetCol, targetRow) and smoothly displaces colliding tiles.
ReflowResult ReflowForDrag(const std::vector<TileRecord> &currentTiles,
                           const std::string &draggedUid,
                           int targetCol,
                           int targetRow,
                           uint8_t maxCols = kCC27GridCols,
                           uint8_t maxRows = kCC27GridRows);

// Live curved-handle resize snapping with 27.3 rubber-band curves:
ResizeSnapResult SnapResizeTarget(const GridSize &startSize,
                                  double deltaX,
                                  double deltaY,
                                  double cellSize,
                                  double spacing,
                                  const std::vector<GridSize> &supportedSizes);

// Live resize collision reflow:
// Resizes `resizedUid` to `newSize` (shifting origin left/up only if needed to stay in grid)
// and smoothly displaces colliding neighbors.
ReflowResult ReflowForResize(const std::vector<TileRecord> &currentTiles,
                             const std::string &resizedUid,
                             const GridSize &newSize,
                             uint8_t maxCols = kCC27GridCols,
                             uint8_t maxRows = kCC27GridRows);

// Cross-page move with automatic reflow on destination page
bool MoveTileAcrossPages(std::vector<PageRecord> &pages,
                         size_t fromPageIdx,
                         size_t toPageIdx,
                         const std::string &tileUid,
                         int targetCol,
                         int targetRow);

// Ensure a trailing empty Custom page exists when entering edit mode; prune empty trailing pages on exit
void EnsureTrailingEmptyPage(std::vector<PageRecord> &pages);
void PruneEmptyTrailingPages(std::vector<PageRecord> &pages);

// Build authentic iOS 27.3 default 3-page layout (Page 0 Favorites, Page 1 Media, Page 2 Connectivity)
std::vector<PageRecord> BuildDefault27Pages();

} // namespace cc27
