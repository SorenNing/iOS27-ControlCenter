#include "CC27GridModel.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>

namespace cc27 {

namespace {

static bool OccupiesGrid(const std::array<bool, kCC27GridCols * kCC27GridRows> &occ,
                         uint8_t col, uint8_t row, uint8_t cols, uint8_t rows,
                         uint8_t maxCols, uint8_t maxRows) {
    if (cols == 0 || rows == 0) return true;
    if (col + cols > maxCols || row + rows > maxRows) return true;
    for (uint8_t r = row; r < row + rows; ++r) {
        for (uint8_t c = col; c < col + cols; ++c) {
            if (occ[r * maxCols + c]) return true;
        }
    }
    return false;
}

static void MarkGrid(std::array<bool, kCC27GridCols * kCC27GridRows> &occ,
                     const GridRect &rect,
                     uint8_t maxCols) {
    for (uint8_t r = rect.row; r < rect.row + rect.rows; ++r) {
        for (uint8_t c = rect.col; c < rect.col + rect.cols; ++c) {
            occ[r * maxCols + c] = true;
        }
    }
}

static bool FindNearestSlot(const std::array<bool, kCC27GridCols * kCC27GridRows> &occ,
                            const GridRect &orig,
                            uint8_t &outCol,
                            uint8_t &outRow,
                            uint8_t maxCols,
                            uint8_t maxRows) {
    // Prefer staying in same row or moving slightly down; minimize Manhattan distance with mild downward bias
    bool found = false;
    double bestScore = std::numeric_limits<double>::infinity();
    uint8_t bestC = 0, bestR = 0;

    for (uint8_t r = 0; r + orig.rows <= maxRows; ++r) {
        for (uint8_t c = 0; c + orig.cols <= maxCols; ++c) {
            if (!OccupiesGrid(occ, c, r, orig.cols, orig.rows, maxCols, maxRows)) {
                int dr = (int)r - (int)orig.row;
                int dc = (int)c - (int)orig.col;
                // Moving slightly down or sideways feels natural; moving far up feels jarring
                double score = std::abs(dc) * 1.1 + (dr >= 0 ? dr * 1.0 : std::abs(dr) * 1.45);
                if (score < bestScore) {
                    bestScore = score;
                    bestC = c;
                    bestR = r;
                    found = true;
                }
            }
        }
    }
    if (found) {
        outCol = bestC;
        outRow = bestR;
    }
    return found;
}

static ReflowResult PackAroundLocked(const std::vector<TileRecord> &currentTiles,
                                     size_t lockedIndex,
                                     const GridRect &lockedRect,
                                     uint8_t maxCols,
                                     uint8_t maxRows) {
    ReflowResult res;
    if (!RectFitsGrid(lockedRect, maxCols, maxRows) || lockedIndex >= currentTiles.size()) {
        res.ok = false;
        return res;
    }

    std::array<bool, kCC27GridCols * kCC27GridRows> occ{};
    occ.fill(false);

    std::vector<TileRecord> placed;
    placed.reserve(currentTiles.size());

    TileRecord lockedTile = currentTiles[lockedIndex];
    lockedTile.rect = lockedRect;
    MarkGrid(occ, lockedTile.rect, maxCols);
    placed.push_back(lockedTile);

    // Collect remaining tiles in reading order (row, col), keeping original order as tie-breaker
    std::vector<size_t> others;
    others.reserve(currentTiles.size() - 1);
    for (size_t i = 0; i < currentTiles.size(); ++i) {
        if (i != lockedIndex) others.push_back(i);
    }
    std::stable_sort(others.begin(), others.end(), [&](size_t a, size_t b) {
        const auto &ra = currentTiles[a].rect;
        const auto &rb = currentTiles[b].rect;
        if (ra.row != rb.row) return ra.row < rb.row;
        return ra.col < rb.col;
    });

    // Pass 1: Keep all non-colliding tiles exactly where they already sit so unrelated rows never jump!
    std::vector<size_t> colliding;
    for (size_t idx : others) {
        const TileRecord &t = currentTiles[idx];
        if (!OccupiesGrid(occ, t.rect.col, t.rect.row, t.rect.cols, t.rect.rows, maxCols, maxRows)) {
            MarkGrid(occ, t.rect, maxCols);
            placed.push_back(t);
        } else {
            colliding.push_back(idx);
        }
    }

    // Pass 2: Place colliding tiles into their nearest non-overlapping slots
    for (size_t idx : colliding) {
        TileRecord t = currentTiles[idx];
        uint8_t nc = 0, nr = 0;
        if (FindNearestSlot(occ, t.rect, nc, nr, maxCols, maxRows)) {
            t.rect.col = nc;
            t.rect.row = nr;
            MarkGrid(occ, t.rect, maxCols);
            placed.push_back(t);
        } else {
            res.spilled.push_back(t);
        }
    }

    // Pass 3: If anything spilled because non-colliding tiles fragmented the bottom,
    // retry with a full reading-order compact repack around lockedRect before spilling.
    if (!res.spilled.empty()) {
        occ.fill(false);
        placed.clear();
        res.spilled.clear();
        MarkGrid(occ, lockedTile.rect, maxCols);
        placed.push_back(lockedTile);

        for (size_t idx : others) {
            TileRecord t = currentTiles[idx];
            uint8_t nc = 0, nr = 0;
            bool okSlot = false;
            for (uint8_t r = 0; r + t.rect.rows <= maxRows && !okSlot; ++r) {
                for (uint8_t c = 0; c + t.rect.cols <= maxCols && !okSlot; ++c) {
                    if (!OccupiesGrid(occ, c, r, t.rect.cols, t.rect.rows, maxCols, maxRows)) {
                        nc = c;
                        nr = r;
                        okSlot = true;
                    }
                }
            }
            if (okSlot) {
                t.rect.col = nc;
                t.rect.row = nr;
                MarkGrid(occ, t.rect, maxCols);
                placed.push_back(t);
            } else {
                res.spilled.push_back(t);
            }
        }
    }

    res.ok = true;
    res.tiles = std::move(placed);
    return res;
}

} // namespace

bool RectFitsGrid(const GridRect &r, uint8_t maxCols, uint8_t maxRows) {
    if (r.cols == 0 || r.rows == 0) return false;
    if (r.col >= maxCols || r.row >= maxRows) return false;
    if ((uint16_t)r.col + (uint16_t)r.cols > maxCols) return false;
    if ((uint16_t)r.row + (uint16_t)r.rows > maxRows) return false;
    return true;
}

bool RectsOverlap(const GridRect &a, const GridRect &b) {
    if (a.col + a.cols <= b.col || b.col + b.cols <= a.col) return false;
    if (a.row + a.rows <= b.row || b.row + b.rows <= a.row) return false;
    return true;
}

bool PageHasNoOverlaps(const std::vector<TileRecord> &tiles, uint8_t maxCols, uint8_t maxRows) {
    for (size_t i = 0; i < tiles.size(); ++i) {
        if (!RectFitsGrid(tiles[i].rect, maxCols, maxRows)) return false;
        for (size_t j = i + 1; j < tiles.size(); ++j) {
            if (RectsOverlap(tiles[i].rect, tiles[j].rect)) return false;
        }
    }
    return true;
}

std::vector<GridSize> DefaultSupportedSizesForModule(const std::string &moduleId, TileSourceKind kind) {
    if (kind == TileSourceKind::MediaCard ||
        moduleId == "com.apple.mediaremote.controlcenter.nowplaying") {
        return { {2, 2}, {4, 2}, {4, 4} };
    }
    if (kind == TileSourceKind::StandaloneConnectivity) {
        return { {1, 1}, {2, 1}, {2, 2}, {4, 1} };
    }
    if (moduleId == "com.apple.control-center.ConnectivityModule") {
        return { {2, 2}, {4, 2} };
    }
    if (moduleId == "com.apple.control-center.DisplayModule" ||
        moduleId == "com.apple.mediaremote.controlcenter.audio" ||
        moduleId == "com.apple.control-center.KeyboardBrightnessModule") {
        return { {1, 2}, {2, 1}, {2, 2} };
    }
    if (moduleId == "com.apple.FocusUIModule" ||
        moduleId == "com.apple.mediaremote.controlcenter.airplaymirroring" ||
        moduleId == "com.apple.Home.ControlCenterSingleTile") {
        return { {1, 1}, {2, 1}, {2, 2} };
    }
    if (moduleId == "com.apple.Home.ControlCenter") {
        return { {2, 2}, {4, 2}, {4, 4} };
    }
    if (kind == TileSourceKind::SystemAction || kind == TileSourceKind::AppLauncher) {
        return { {1, 1}, {2, 1}, {2, 2} };
    }
    // Standard toggle / utility / third-party CC modules support 1x1 circle, 2x1 pill, and 2x2 square
    return { {1, 1}, {2, 1}, {2, 2} };
}

bool FindFirstFreeSlot(const std::vector<TileRecord> &tiles,
                       uint8_t cols,
                       uint8_t rows,
                       uint8_t &outCol,
                       uint8_t &outRow,
                       const std::string &ignoreUid,
                       uint8_t maxCols,
                       uint8_t maxRows) {
    if (cols == 0 || rows == 0 || cols > maxCols || rows > maxRows) return false;
    std::array<bool, kCC27GridCols * kCC27GridRows> occ{};
    occ.fill(false);
    for (const auto &t : tiles) {
        if (!ignoreUid.empty() && t.uid == ignoreUid) continue;
        if (RectFitsGrid(t.rect, maxCols, maxRows)) {
            MarkGrid(occ, t.rect, maxCols);
        }
    }
    for (uint8_t r = 0; r + rows <= maxRows; ++r) {
        for (uint8_t c = 0; c + cols <= maxCols; ++c) {
            if (!OccupiesGrid(occ, c, r, cols, rows, maxCols, maxRows)) {
                outCol = c;
                outRow = r;
                return true;
            }
        }
    }
    return false;
}

ReflowResult ReflowForDrag(const std::vector<TileRecord> &currentTiles,
                           const std::string &draggedUid,
                           int targetCol,
                           int targetRow,
                           uint8_t maxCols,
                           uint8_t maxRows) {
    ReflowResult fail;
    size_t idx = currentTiles.size();
    for (size_t i = 0; i < currentTiles.size(); ++i) {
        if (currentTiles[i].uid == draggedUid) {
            idx = i;
            break;
        }
    }
    if (idx == currentTiles.size()) return fail;

    const GridRect &orig = currentTiles[idx].rect;
    int maxC = (int)maxCols - (int)orig.cols;
    int maxR = (int)maxRows - (int)orig.rows;
    if (maxC < 0 || maxR < 0) return fail;

    int clampedC = std::max(0, std::min(targetCol, maxC));
    int clampedR = std::max(0, std::min(targetRow, maxR));

    GridRect locked{ (uint8_t)clampedC, (uint8_t)clampedR, orig.cols, orig.rows };
    return PackAroundLocked(currentTiles, idx, locked, maxCols, maxRows);
}

ResizeSnapResult SnapResizeTarget(const GridSize &startSize,
                                  double deltaX,
                                  double deltaY,
                                  double cellSize,
                                  double spacing,
                                  const std::vector<GridSize> &supportedSizes) {
    ResizeSnapResult out;
    out.snappedSize = startSize;
    if (supportedSizes.empty()) return out;

    double step = cellSize + spacing;
    double startW = startSize.cols * cellSize + (startSize.cols - 1) * spacing;
    double startH = startSize.rows * cellSize + (startSize.rows - 1) * spacing;
    double desiredW = startW + deltaX;
    double desiredH = startH + deltaY;

    // Pick closest supported size in pixel space
    double bestDist = std::numeric_limits<double>::infinity();
    uint8_t minC = 4, maxC = 1, minR = 8, maxR = 1;
    for (const auto &s : supportedSizes) {
        minC = std::min(minC, s.cols);
        maxC = std::max(maxC, s.cols);
        minR = std::min(minR, s.rows);
        maxR = std::max(maxR, s.rows);
        double sw = s.cols * cellSize + (s.cols - 1) * spacing;
        double sh = s.rows * cellSize + (s.rows - 1) * spacing;
        double dx = desiredW - sw;
        double dy = desiredH - sh;
        double dist = dx * dx + dy * dy;
        if (dist < bestDist) {
            bestDist = dist;
            out.snappedSize = s;
        }
    }

    // Apply iOS 27.3 rubber-banding when pulling past min/max supported bounds
    double minW = minC * cellSize + (minC - 1) * spacing;
    double maxW = maxC * cellSize + (maxC - 1) * spacing;
    double minH = minR * cellSize + (minR - 1) * spacing;
    double maxH = maxR * cellSize + (maxR - 1) * spacing;

    if (desiredW > maxW) {
        out.rubberbandDX = CC27RubberbandOffset(desiredW - maxW, kCC27OversizeRubberbandRange);
    } else if (desiredW < minW) {
        out.rubberbandDX = CC27RubberbandOffset(desiredW - minW, kCC27UndersizeRubberbandRange);
    } else {
        // Gentle elastic pull toward finger between discrete steps
        double snappedW = out.snappedSize.cols * cellSize + (out.snappedSize.cols - 1) * spacing;
        out.rubberbandDX = CC27RubberbandOffset(desiredW - snappedW, step * 0.28);
    }

    if (desiredH > maxH) {
        out.rubberbandDY = CC27RubberbandOffset(desiredH - maxH, kCC27OversizeRubberbandRange);
    } else if (desiredH < minH) {
        out.rubberbandDY = CC27RubberbandOffset(desiredH - minH, kCC27UndersizeRubberbandRange);
    } else {
        double snappedH = out.snappedSize.rows * cellSize + (out.snappedSize.rows - 1) * spacing;
        out.rubberbandDY = CC27RubberbandOffset(desiredH - snappedH, step * 0.28);
    }

    return out;
}

ReflowResult ReflowForResize(const std::vector<TileRecord> &currentTiles,
                             const std::string &resizedUid,
                             const GridSize &newSize,
                             uint8_t maxCols,
                             uint8_t maxRows) {
    ReflowResult fail;
    size_t idx = currentTiles.size();
    for (size_t i = 0; i < currentTiles.size(); ++i) {
        if (currentTiles[i].uid == resizedUid) {
            idx = i;
            break;
        }
    }
    if (idx == currentTiles.size()) return fail;
    if (newSize.cols == 0 || newSize.rows == 0 || newSize.cols > maxCols || newSize.rows > maxRows) {
        return fail;
    }

    const GridRect &orig = currentTiles[idx].rect;
    uint8_t col = orig.col;
    uint8_t row = orig.row;
    if (col + newSize.cols > maxCols) col = (uint8_t)(maxCols - newSize.cols);
    if (row + newSize.rows > maxRows) row = (uint8_t)(maxRows - newSize.rows);

    GridRect locked{ col, row, newSize.cols, newSize.rows };
    return PackAroundLocked(currentTiles, idx, locked, maxCols, maxRows);
}

bool MoveTileAcrossPages(std::vector<PageRecord> &pages,
                         size_t fromPageIdx,
                         size_t toPageIdx,
                         const std::string &tileUid,
                         int targetCol,
                         int targetRow) {
    if (fromPageIdx >= pages.size() || toPageIdx >= pages.size()) return false;
    if (fromPageIdx == toPageIdx) {
        auto r = ReflowForDrag(pages[fromPageIdx].tiles, tileUid, targetCol, targetRow);
        if (!r.ok || !r.spilled.empty()) return false;
        pages[fromPageIdx].tiles = std::move(r.tiles);
        return true;
    }

    auto &src = pages[fromPageIdx].tiles;
    auto it = std::find_if(src.begin(), src.end(), [&](const TileRecord &t) { return t.uid == tileUid; });
    if (it == src.end()) return false;

    TileRecord moved = *it;
    std::vector<TileRecord> dstCandidate = pages[toPageIdx].tiles;
    moved.rect.col = (uint8_t)std::max(0, std::min(targetCol, (int)kCC27GridCols - (int)moved.rect.cols));
    moved.rect.row = (uint8_t)std::max(0, std::min(targetRow, (int)kCC27GridRows - (int)moved.rect.rows));
    dstCandidate.push_back(moved);

    auto r = ReflowForDrag(dstCandidate, moved.uid, targetCol, targetRow);
    if (!r.ok) return false;
    if (!r.spilled.empty()) {
        // Spill into a following page if destination is completely full
        if (toPageIdx + 1 >= pages.size()) {
            PageRecord extra;
            extra.pageId = "page.custom." + std::to_string(pages.size());
            extra.title = "自定义";
            extra.symbolName = "square.grid.2x2.fill";
            extra.kind = PageKind::Custom;
            pages.push_back(extra);
        }
        for (auto &sp : r.spilled) {
            uint8_t fc = 0, fr = 0;
            if (FindFirstFreeSlot(pages[toPageIdx + 1].tiles, sp.rect.cols, sp.rect.rows, fc, fr)) {
                sp.rect.col = fc;
                sp.rect.row = fr;
                pages[toPageIdx + 1].tiles.push_back(sp);
            } else {
                return false;
            }
        }
    }

    src.erase(it);
    pages[toPageIdx].tiles = std::move(r.tiles);
    return true;
}

void EnsureTrailingEmptyPage(std::vector<PageRecord> &pages) {
    if (pages.empty() || !pages.back().tiles.empty()) {
        PageRecord blank;
        blank.pageId = "page.blank." + std::to_string(pages.size());
        blank.title = "空白页";
        blank.symbolName = "circle.grid.2x2";
        blank.kind = PageKind::Custom;
        pages.push_back(std::move(blank));
    }
}

void PruneEmptyTrailingPages(std::vector<PageRecord> &pages) {
    while (pages.size() > 1 && pages.back().tiles.empty() && pages.back().kind == PageKind::Custom) {
        pages.pop_back();
    }
}

std::vector<PageRecord> BuildDefault27Pages() {
    std::vector<PageRecord> pages;

    auto makeTile = [](const char *uid, const char *modId, TileSourceKind kind,
                       uint8_t col, uint8_t row, uint8_t cols, uint8_t rows) {
        TileRecord t;
        t.uid = uid;
        t.moduleId = modId;
        t.sourceKind = kind;
        t.rect = { col, row, cols, rows };
        t.supportedSizes = DefaultSupportedSizesForModule(modId, kind);
        return t;
    };

    // ========================================================================
    // Page 0: Favorites (❤️ 常用) — 100% controlled by CC27, authentic 27.3 layout
    // ========================================================================
    PageRecord fav;
    fav.pageId = "page.favorites";
    fav.title = "常用";
    fav.symbolName = "heart.fill";
    fav.kind = PageKind::Favorites;
    fav.tiles = {
        makeTile("fav.connectivity", "com.apple.control-center.ConnectivityModule",             TileSourceKind::NativeModule, 0, 0, 2, 2),
        makeTile("fav.nowplaying",   "com.apple.mediaremote.controlcenter.nowplaying",          TileSourceKind::NativeModule, 2, 0, 2, 2),
        makeTile("fav.orientation",  "com.apple.control-center.OrientationLockModule",          TileSourceKind::NativeModule, 0, 2, 1, 1),
        makeTile("fav.mirroring",    "com.apple.mediaremote.controlcenter.airplaymirroring",    TileSourceKind::NativeModule, 1, 2, 1, 1),
        makeTile("fav.focus",        "com.apple.FocusUIModule",                                 TileSourceKind::NativeModule, 0, 3, 2, 1),
        makeTile("fav.display",      "com.apple.control-center.DisplayModule",                  TileSourceKind::NativeModule, 2, 2, 1, 2),
        makeTile("fav.audio",        "com.apple.mediaremote.controlcenter.audio",               TileSourceKind::NativeModule, 3, 2, 1, 2),
        makeTile("fav.flashlight",   "com.apple.control-center.FlashlightModule",               TileSourceKind::NativeModule, 0, 4, 1, 1),
        makeTile("fav.timer",        "com.apple.mobiletimer.controlcenter.timer",               TileSourceKind::NativeModule, 1, 4, 1, 1),
        makeTile("fav.calculator",   "com.apple.control-center.CalculatorModule",               TileSourceKind::NativeModule, 2, 4, 1, 1),
        makeTile("fav.camera",       "com.apple.control-center.CameraModule",                   TileSourceKind::NativeModule, 3, 4, 1, 1),
        makeTile("fav.lowpower",     "com.apple.control-center.LowPowerModule",                 TileSourceKind::NativeModule, 0, 5, 1, 1),
        makeTile("fav.appearance",   "com.apple.control-center.AppearanceModule",               TileSourceKind::NativeModule, 1, 5, 1, 1),
        makeTile("fav.screencap",    "com.apple.replaykit.controlcenter.screencapture",         TileSourceKind::NativeModule, 2, 5, 1, 1),
        makeTile("fav.alarm",        "com.apple.control-center.AlarmModule",                    TileSourceKind::NativeModule, 3, 5, 1, 1),
    };
    pages.push_back(std::move(fav));

    // ========================================================================
    // Page 1: Media (🎵 媒体) — Full 27.3 Now Playing page
    // ========================================================================
    PageRecord media;
    media.pageId = "page.media";
    media.title = "媒体";
    media.symbolName = "play.fill";
    media.kind = PageKind::Media;
    media.tiles = {
        makeTile("media.nowplaying", "cc27.media.fullcard", TileSourceKind::MediaCard, 0, 0, 4, 4),
    };
    pages.push_back(std::move(media));

    // ========================================================================
    // Page 2: Connectivity (📡 连接) — Full 27.3 independent wireless controls
    // ========================================================================
    PageRecord conn;
    conn.pageId = "page.connectivity";
    conn.title = "连接";
    conn.symbolName = "antenna.radiowaves.left.and.right";
    conn.kind = PageKind::Connectivity;
    conn.tiles = {
        makeTile("conn.airplane",  "cc27.conn.airplane",  TileSourceKind::StandaloneConnectivity, 0, 0, 4, 1),
        makeTile("conn.airdrop",   "cc27.conn.airdrop",   TileSourceKind::StandaloneConnectivity, 0, 1, 4, 1),
        makeTile("conn.wifi",      "cc27.conn.wifi",      TileSourceKind::StandaloneConnectivity, 0, 2, 4, 1),
        makeTile("conn.cellular",  "cc27.conn.cellular",  TileSourceKind::StandaloneConnectivity, 0, 3, 4, 1),
        makeTile("conn.bluetooth", "cc27.conn.bluetooth", TileSourceKind::StandaloneConnectivity, 0, 4, 4, 1),
        makeTile("conn.hotspot",   "cc27.conn.hotspot",   TileSourceKind::StandaloneConnectivity, 0, 5, 4, 1),
        makeTile("conn.vpn",       "cc27.conn.vpn",       TileSourceKind::StandaloneConnectivity, 0, 6, 4, 1),
    };
    pages.push_back(std::move(conn));

    return pages;
}

} // namespace cc27
