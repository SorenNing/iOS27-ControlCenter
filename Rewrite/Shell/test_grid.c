#include "C27ShellGrid.h"
#include <assert.h>
#include <stdio.h>

static bool covers(C27ShellGridSize grid, C27ShellGridRange rect, unsigned x, unsigned y) {
    if (rect.first == C27ShellGridNotFound || !rect.size.columns || !rect.size.rows) return false;
    const unsigned left = (unsigned)(rect.first % grid.columns) + 1;
    const unsigned top = (unsigned)(rect.first / grid.columns) + 1;
    if (rect.first >= (unsigned)grid.columns * grid.rows ||
        left + rect.size.columns > (unsigned)grid.columns + 1 ||
        top + rect.size.rows > (unsigned)grid.rows + 1) return false;
    return x >= left && x < left + rect.size.columns && y >= top && y < top + rect.size.rows;
}

int main(void) {
    const C27ShellGridSize grid = {4, 5};
    for (unsigned i = 0; i < 20; ++i) {
        C27ShellGridCoordinate point = C27ShellGridPosition(grid, i);
        assert(point.column == 1 + i % 4 && point.row == 1 + i / 4);
        assert(C27ShellGridIndex(grid, point) == i);
    }
    assert(C27ShellGridIndex(grid, (C27ShellGridCoordinate){0, 1}) == C27ShellGridNotFound);
    assert(C27ShellGridIndex(grid, (C27ShellGridCoordinate){5, 1}) == C27ShellGridNotFound);
    assert(C27ShellGridPosition(grid, 20).row == C27ShellGridNotFound);
    assert(C27ShellGridPosition((C27ShellGridSize){0, 5}, 0).column == C27ShellGridNotFound);
    C27ShellGridSize largest = {UINT16_MAX, UINT16_MAX};
    uint64_t last = C27ShellGridIndex(largest, (C27ShellGridCoordinate){UINT16_MAX, UINT16_MAX});
    assert(last == (uint64_t)UINT16_MAX * UINT16_MAX - 1);
    assert(C27ShellGridPosition(largest, last).row == UINT16_MAX);
    assert(!C27ShellGridContainsRange(grid, (C27ShellGridRange){3, {2, 1}}));
    assert(!C27ShellGridContainsRange(grid, (C27ShellGridRange){16, {1, 2}}));
    size_t pairs = 0;
    for (unsigned i = 0; i <= 20; ++i)
        for (unsigned j = 0; j <= 20; ++j)
            for (uint16_t a = 0; a <= 4; ++a)
                for (uint16_t b = 0; b <= 5; ++b)
                    for (uint16_t c = 0; c <= 4; ++c)
                        for (uint16_t d = 0; d <= 5; ++d) {
                            C27ShellGridRange p = {i, {a, b}}, q = {j, {c, d}};
                            C27ShellGridRange overlap = C27ShellGridIntersect(grid, p, q);
                            bool any = false;
                            for (unsigned y = 1; y <= 5; ++y)
                                for (unsigned x = 1; x <= 4; ++x) {
                                    bool found = covers(grid, p, x, y) && covers(grid, q, x, y);
                                    assert(found == covers(grid, overlap, x, y));
                                    any |= found;
                                }
                            assert(any == (overlap.first != C27ShellGridNotFound));
                            assert(any == C27ShellGridContainsRange(grid, overlap));
                            ++pairs;
                        }
    printf("SHELL_GRID_OK pairs=%zu\n", pairs);
    return 0;
}
