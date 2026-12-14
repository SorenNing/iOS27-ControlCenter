#ifndef C27_SHELL_GRID_H
#define C27_SHELL_GRID_H

#include <stdbool.h>
#include <stdint.h>

// Layout math only; does not choose where to move or displace a tile.
// Runtime coordinates are one-based; linear cells are row-major and zero-based.
// This does not describe or write the legacy on-disk format.
#define C27ShellGridNotFound UINT64_C(0x7fffffffffffffff)

typedef struct { uint16_t columns, rows; } C27ShellGridSize;
typedef struct { uint64_t column, row; } C27ShellGridCoordinate;
typedef struct { uint64_t first; C27ShellGridSize size; } C27ShellGridRange;

static inline uint64_t C27ShellGridIndex(C27ShellGridSize grid, C27ShellGridCoordinate position) {
    if (!position.column || position.column > grid.columns || !position.row || position.row > grid.rows)
        return C27ShellGridNotFound;
    return (position.row - 1) * grid.columns + position.column - 1;
}

static inline C27ShellGridCoordinate C27ShellGridPosition(C27ShellGridSize grid, uint64_t index) {
    if (!grid.columns || index >= (uint64_t)grid.columns * grid.rows)
        return (C27ShellGridCoordinate){C27ShellGridNotFound, C27ShellGridNotFound};
    return (C27ShellGridCoordinate){1 + index % grid.columns, 1 + index / grid.columns};
}

static inline bool C27ShellGridContainsRange(C27ShellGridSize grid, C27ShellGridRange range) {
    if (!range.size.columns || !range.size.rows || range.size.columns > grid.columns || range.size.rows > grid.rows)
        return false;
    C27ShellGridCoordinate start = C27ShellGridPosition(grid, range.first);
    return start.column <= (uint64_t)grid.columns - range.size.columns + 1 &&
           start.row <= (uint64_t)grid.rows - range.size.rows + 1;
}

static inline C27ShellGridRange C27ShellGridIntersect(C27ShellGridSize grid, C27ShellGridRange a, C27ShellGridRange b) {
    const C27ShellGridRange empty = {C27ShellGridNotFound, {0, 0}};
    if (!C27ShellGridContainsRange(grid, a) || !C27ShellGridContainsRange(grid, b)) return empty;
    C27ShellGridCoordinate p = C27ShellGridPosition(grid, a.first), q = C27ShellGridPosition(grid, b.first);
    const uint64_t x = p.column > q.column ? p.column : q.column;
    const uint64_t y = p.row > q.row ? p.row : q.row;
    const uint64_t ar = p.column + a.size.columns, br = q.column + b.size.columns;
    const uint64_t ab = p.row + a.size.rows, bb = q.row + b.size.rows;
    const uint64_t right = ar < br ? ar : br, bottom = ab < bb ? ab : bb;
    if (x >= right || y >= bottom) return empty;
    return (C27ShellGridRange){C27ShellGridIndex(grid, (C27ShellGridCoordinate){x, y}),
                               {(uint16_t)(right - x), (uint16_t)(bottom - y)}};
}

#endif
