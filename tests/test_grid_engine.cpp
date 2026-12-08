#include "../common/CC27GridModel.h"
#include "../common/CC27Metrics.h"
#include <cassert>
#include <cmath>
#include <iostream>
#include <random>
#include <set>

using namespace cc27;

static void TestDefaultPagesAndMetrics() {
    auto pages = BuildDefault27Pages();
    assert(pages.size() == 3);
    assert(pages[0].kind == PageKind::Favorites);
    assert(pages[1].kind == PageKind::Media);
    assert(pages[2].kind == PageKind::Connectivity);
    assert(pages[0].tiles.size() == 15);
    assert(pages[1].tiles.size() == 1);
    assert(pages[2].tiles.size() == 7);

    for (const auto &p : pages) {
        assert(PageHasNoOverlaps(p.tiles));
        std::set<std::string> uids;
        for (const auto &t : p.tiles) {
            assert(!t.uid.empty());
            assert(!t.moduleId.empty());
            assert(uids.insert(t.uid).second);
            assert(!t.supportedSizes.empty());
        }
    }

    // Geometry checks
    double cell = CC27ComputeCellSize(430.0, 932.0, 150.0, 90.0);
    assert(cell >= 60.0 && cell <= 82.0);
    assert(std::fabs(CC27CornerRadiusForTile(70.0, 70.0, 1, 1) - 35.0) < 1e-6);
    assert(std::fabs(CC27CornerRadiusForTile(154.0, 70.0, 2, 1) - 35.0) < 1e-6);
    assert(std::fabs(CC27CornerRadiusForTile(70.0, 154.0, 1, 2) - 35.0) < 1e-6);
    assert(std::fabs(CC27CornerRadiusForTile(322.0, 322.0, 4, 4) - 34.0) < 1e-6);

    // Rubber-banding bounds
    double rbOver = CC27RubberbandOffset(500.0, kCC27OversizeRubberbandRange);
    assert(rbOver > 0.0 && rbOver < kCC27OversizeRubberbandRange);
    double rbUnder = CC27RubberbandOffset(-500.0, kCC27UndersizeRubberbandRange);
    assert(rbUnder < 0.0 && rbUnder > -kCC27UndersizeRubberbandRange);
}

static void TestDragAndResizeReflow() {
    auto pages = BuildDefault27Pages();
    auto fav = pages[0].tiles;

    // Drag flashlight (0,4) directly onto connectivity (0,0): must reflow cleanly with 0 overlaps & 0 spills
    auto r1 = ReflowForDrag(fav, "fav.flashlight", 0, 0);
    assert(r1.ok);
    assert(r1.spilled.empty());
    assert(r1.tiles.size() == fav.size());
    assert(PageHasNoOverlaps(r1.tiles));

    // Resize orientation lock (0,2, 1x1) -> 2x2: must push neighbors cleanly with 0 overlaps & 0 spills
    auto r2 = ReflowForResize(fav, "fav.orientation", {2, 2});
    assert(r2.ok);
    assert(r2.spilled.empty());
    assert(r2.tiles.size() == fav.size());
    assert(PageHasNoOverlaps(r2.tiles));
    bool foundResized = false;
    for (const auto &t : r2.tiles) {
        if (t.uid == "fav.orientation") {
            assert(t.rect.cols == 2 && t.rect.rows == 2);
            foundResized = true;
        }
    }
    assert(foundResized);

    // Resize camera on right edge (3,4, 1x1) -> 2x1: must shift origin left to col=2 and stay in bounds
    auto r3 = ReflowForResize(fav, "fav.camera", {2, 1});
    assert(r3.ok);
    assert(r3.spilled.empty());
    assert(PageHasNoOverlaps(r3.tiles));
    for (const auto &t : r3.tiles) {
        if (t.uid == "fav.camera") {
            assert(t.rect.col == 2 && t.rect.cols == 2 && t.rect.rows == 1);
        }
    }

    // SnapResizeTarget test
    auto supported = DefaultSupportedSizesForModule("cc27.conn.wifi", TileSourceKind::StandaloneConnectivity);
    auto snap = SnapResizeTarget({1, 1}, 170.0, 0.0, 72.0, 14.0, supported);
    assert(snap.snappedSize.cols >= 2 && snap.snappedSize.rows == 1);
}

static void TestCrossPageMoveAndTrailingEmptyPages() {
    auto pages = BuildDefault27Pages();
    EnsureTrailingEmptyPage(pages);
    assert(pages.size() == 4);
    assert(pages[3].tiles.empty());

    // Move Wi-Fi from Page 2 (Connectivity) to Page 3 (Blank page)
    bool moved = MoveTileAcrossPages(pages, 2, 3, "conn.wifi", 0, 0);
    assert(moved);
    assert(pages[2].tiles.size() == 6);
    assert(pages[3].tiles.size() == 1);
    assert(PageHasNoOverlaps(pages[2].tiles));
    assert(PageHasNoOverlaps(pages[3].tiles));

    // Ensuring trailing blank adds page 4, pruning removes only empty trailing custom page
    EnsureTrailingEmptyPage(pages);
    assert(pages.size() == 5);
    PruneEmptyTrailingPages(pages);
    assert(pages.size() == 4);
}

static void TestFuzzReflow10000() {
    std::mt19937 rng(20261208);
    auto basePages = BuildDefault27Pages();
    std::vector<TileRecord> tiles = basePages[0].tiles;

    int dragSuccess = 0;
    int resizeSuccess = 0;
    for (int iter = 0; iter < 10000; ++iter) {
        size_t idx = rng() % tiles.size();
        const std::string uid = tiles[idx].uid;
        if ((iter & 1) == 0) {
            int tc = (int)(rng() % kCC27GridCols);
            int tr = (int)(rng() % kCC27GridRows);
            auto r = ReflowForDrag(tiles, uid, tc, tr);
            assert(r.ok);
            assert(PageHasNoOverlaps(r.tiles));
            if (r.spilled.empty()) {
                assert(r.tiles.size() == tiles.size());
                tiles = std::move(r.tiles);
                ++dragSuccess;
            }
        } else {
            // Keep realistic occupancy (<=26/32 cells) while still stressing resize up & down
            int totalCells = 0;
            for (const auto &t : tiles) totalCells += t.rect.cols * t.rect.rows;
            const auto &sizes = tiles[idx].supportedSizes;
            GridSize ns = (totalCells >= 26) ? sizes.front() : sizes[rng() % sizes.size()];
            auto r = ReflowForResize(tiles, uid, ns);
            assert(r.ok);
            assert(PageHasNoOverlaps(r.tiles));
            if (r.spilled.empty()) {
                assert(r.tiles.size() == tiles.size());
                tiles = std::move(r.tiles);
                ++resizeSuccess;
            }
        }
    }
    assert(dragSuccess > 4000);
    assert(resizeSuccess > 4000);
    std::cout << "GRID_ENGINE_FUZZ_OK iters=10000 dragSuccess=" << dragSuccess
              << " resizeSuccess=" << resizeSuccess << "\n";
}

int main() {
    TestDefaultPagesAndMetrics();
    TestDragAndResizeReflow();
    TestCrossPageMoveAndTrailingEmptyPages();
    TestFuzzReflow10000();
    std::cout << "ALL_CC27_GRID_TESTS_PASSED\n";
    return 0;
}
