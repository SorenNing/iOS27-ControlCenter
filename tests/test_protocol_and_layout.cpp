#include "../common/CC27Protocol.h"
#include "../common/CC27Metrics.h"
#include <atomic>
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <thread>
#include <vector>

static void TestProtocolPacking(void) {
    assert(sizeof(CC27SlotParams) == 128);
    assert(sizeof(CC27ParamsPoolFile) == 32 + 128 * CC27_MAX_PARAM_SLOTS);

    for (uint32_t code = 0; code <= CC27BackendStatusDisabled; ++code) {
        for (uint32_t tier = 0; tier <= CC27PerfTierHigh; ++tier) {
            uint32_t pid = 12345u + code * 100u + tier;
            uint64_t packed = CC27PackStatusSlot((CC27BackendStatusCode)code, (CC27PerfTier)tier, pid);
            CC27BackendStatusCode outCode = CC27BackendStatusOffline;
            CC27PerfTier outTier = CC27PerfTierEco;
            uint32_t outPid = 0;
            assert(CC27UnpackStatusSlot(packed, &outCode, &outTier, &outPid));
            assert((uint32_t)outCode == code);
            assert((uint32_t)outTier == tier);
            assert(outPid == pid);
        }
    }

    // Invalid version must fail-closed
    CC27BackendStatusCode badCode = CC27BackendStatusReady;
    assert(!CC27UnpackStatusSlot(0x0000999900000101ULL, &badCode, nullptr, nullptr));

    // Backdrop scale governor checks
    assert(fabsf(CC27BackdropScaleForTier(CC27PerfTierEco, false) - 0.35f) < 1e-5f);
    assert(fabsf(CC27BackdropScaleForTier(CC27PerfTierBalanced, false) - 0.50f) < 1e-5f);
    assert(fabsf(CC27BackdropScaleForTier(CC27PerfTierHigh, false) - 0.75f) < 1e-5f);
    assert(fabsf(CC27BackdropScaleForTier(CC27PerfTierHigh, true) - 0.35f) < 1e-5f);
    assert(fabsf(CC27BackdropScaleForTier(CC27PerfTierBalanced, true) - 0.35f) < 1e-5f);
}

static void TestDisassembled273Metrics(void) {
    // Fluid paging velocity stretch & spread
    assert(fabs(CC27VelocityStretchScale(0.0, false) - 1.0) < 1e-6);
    assert(fabs(CC27VelocityStretchScale(1000.0, false) - 1.03) < 1e-6);
    assert(fabs(CC27VelocityStretchScale(5000.0, false) - 1.03) < 1e-6);
    assert(fabs(CC27VelocityStretchScale(1000.0, true) - 1.05) < 1e-6);
    assert(fabs(CC27VelocityModuleSpreadPt(0.0) - 0.0) < 1e-6);
    assert(fabs(CC27VelocityModuleSpreadPt(1000.0) - 5.0) < 1e-6);
    assert(fabs(CC27VelocityModuleSpreadPt(-500.0) - 2.5) < 1e-6);

    // Rubberband bounds
    assert(fabs(CC27RubberbandOffset(0.0, kCC27OversizeRubberbandRange)) < 1e-6);
    double rbPos = CC27RubberbandOffset(500.0, kCC27OversizeRubberbandRange);
    assert(rbPos > 0.0 && rbPos < kCC27OversizeRubberbandRange);
    double rbNeg = CC27RubberbandOffset(-500.0, kCC27UndersizeRubberbandRange);
    assert(rbNeg < 0.0 && rbNeg > -kCC27UndersizeRubberbandRange);

    // 4-column free-grid supported tile sizes & pill/squircle rules
    assert(CC27IsSupportedTileSize(1, 1) && CC27IsPillOrCircleShape(1, 1));
    assert(CC27IsSupportedTileSize(2, 1) && CC27IsPillOrCircleShape(2, 1));
    assert(CC27IsSupportedTileSize(1, 2) && CC27IsPillOrCircleShape(1, 2));
    assert(CC27IsSupportedTileSize(2, 2) && !CC27IsPillOrCircleShape(2, 2));
    assert(CC27IsSupportedTileSize(4, 2) && !CC27IsPillOrCircleShape(4, 2));
    assert(CC27IsSupportedTileSize(2, 4) && !CC27IsPillOrCircleShape(2, 4));
    assert(!CC27IsSupportedTileSize(3, 3));
    assert(!CC27IsSupportedTileSize(0, 1));

    // Pill radius must equal exact shortSide / 2
    assert(fabs(CC27TileCornerRadiusPt(70.0, 70.0, 1, 1) - 35.0) < 1e-6);
    assert(fabs(CC27TileCornerRadiusPt(154.0, 70.0, 2, 1) - 35.0) < 1e-6);
    assert(fabs(CC27TileCornerRadiusPt(70.0, 154.0, 1, 2) - 35.0) < 1e-6);
    // 2x2 squircle radius clamped in [18..34]
    double r22 = CC27TileCornerRadiusPt(154.0, 154.0, 2, 2);
    assert(r22 >= 18.0 && r22 <= 34.0);

    // Grid overlap & bounds
    CC27GridRect a = {0, 0, 2, 2};
    CC27GridRect b = {2, 0, 2, 2};
    CC27GridRect c = {1, 1, 2, 2};
    CC27GridRect oob = {3, 0, 2, 1};
    assert(CC27GridRectFits(a) && CC27GridRectFits(b) && CC27GridRectFits(c));
    assert(!CC27GridRectFits(oob));
    assert(!CC27GridRectsOverlap(a, b));
    assert(CC27GridRectsOverlap(a, c));
    assert(CC27GridRectsOverlap(b, c));
}

static void TestLockFreeRouteTableConcurrency(void) {
    struct Entry {
        std::atomic<uint32_t> atom{0};
        uint8_t style = 0;
        uint8_t dark = 0;
    };
    Entry table[CC27_ROUTE_TABLE_CAPACITY];
    std::atomic<uint32_t> count{0};

    std::thread writer([&]() {
        for (uint32_t i = 0; i < 64; ++i) {
            table[i].style = (uint8_t)(i % 4);
            table[i].dark = (uint8_t)(i & 1);
            table[i].atom.store(1000u + i, std::memory_order_release);
            count.store(i + 1, std::memory_order_release);
        }
    });

    std::atomic<uint64_t> hits{0};
    auto readerFn = [&]() {
        uint64_t localHits = 0;
        for (int iter = 0; iter < 50000; ++iter) {
            uint32_t target = 1000u + (uint32_t)(iter & 63);
            uint32_t n = count.load(std::memory_order_acquire);
            for (uint32_t i = 0; i < n; ++i) {
                uint32_t a = table[i].atom.load(std::memory_order_acquire);
                if (a == target) {
                    assert(table[i].style == (uint8_t)((target - 1000u) % 4));
                    assert(table[i].dark == (uint8_t)((target - 1000u) & 1));
                    ++localHits;
                    break;
                }
            }
        }
        hits.fetch_add(localHits, std::memory_order_relaxed);
    };

    std::thread r1(readerFn), r2(readerFn);
    writer.join();
    r1.join();
    r2.join();
    assert(hits.load() > 50000);
}

int main(void) {
    TestProtocolPacking();
    TestDisassembled273Metrics();
    TestLockFreeRouteTableConcurrency();
    printf("CC27_PROTOCOL_LAYOUT_CONCURRENCY_OK\n");
    return 0;
}
