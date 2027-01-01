"""Row offsets for successive groups of a fixed width."""

from std.collections import Array
from std.math import ceildiv


# Leave room for all parent rows in signed 32-bit scratch offsets,
# even when the reduction width is only two.
comptime _MaxPositions = 1 << 30


@fieldwise_init
struct Level(Copyable):
    var count: Int
    var groups: Int
    var source: Int
    var target: Int


def _depth[width: Int](n: Int) -> Int:
    comptime assert width >= 2
    var count = n
    var depth = 0
    while count:
        depth += 1
        count = ceildiv(count, width)
        if count == 1:
            break
    return depth


struct LevelLayout[width: Int, limit: Int](Sized):
    """Reserve disjoint rows for each level, with no heap allocation.

    Totals and prefixes both use one slot per non-root group. The
    caller writes per-input prefixes and the final answer directly.
    Offsets fit in signed 32-bit indices, including all intermediate rows.
    """
    comptime Depth = _depth[Self.width](Self.limit)
    var levels: Array[Level, Self.Depth]
    var depth: Int
    var rows: Int

    def __init__(out self, n: Int):
        comptime assert 0 < Self.limit <= _MaxPositions
        debug_assert(0 <= n <= Self.limit)
        self.levels = Array[Level, Self.Depth](fill=Level(0, 0, 0, 0))
        self.depth = 0
        self.rows = 0
        var count = n
        var source = -1
        while count:
            var groups = ceildiv(count, Self.width)
            self.levels[self.depth] = Level(count, groups, source, self.rows)
            self.depth += 1
            source = self.rows
            if groups == 1:
                break
            self.rows += groups
            count = groups

    def __len__(self) -> Int:
        return self.depth
