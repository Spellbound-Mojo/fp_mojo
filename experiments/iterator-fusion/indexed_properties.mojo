"""Integer frequency queries shared by host and device measurements."""

from fp.functions.pipeline import identity
from fp.iteration._views import _MapView, _Stride, _repeat_unchecked
from fp.iteration._view_terminals import _count_equal


comptime Size = 32768
comptime Queries = 1025


def cases() -> List[Tuple[Int, Int, Int]]:
    # The sign of the run width gives the ordering.
    return [(0, 1, 1), (1, -1, 31), (15, 3, 32), (129, -3, 33),
            (Size, 4, Queries), (Size, -1, Queries)]


def pattern(n: Int, width: Int) -> type_of(_repeat_unchecked[True](_Stride(0, 1, 1), 1)):
    # Host checks divisibility, bounds and a nonzero width before launching.
    var copies = abs(width)
    var groups = n // copies
    var first = groups - 2 if width < 0 else -groups
    var step = -2 if width < 0 else 2
    return _repeat_unchecked[True](_Stride(first, groups, step), copies)


def key(i: Int, groups: Int) -> Int:
    if groups == 0:
        return 0
    # Mix hits, gaps, and misses outside both ends.
    var x = 2 * ((i * 997 + 13) % groups) - groups
    if i % 8 == 1:
        return -groups - 1
    if i % 8 == 5:
        return groups
    return x + Int(i % 4 == 3)


def expected(i: Int, n: Int, width: Int) -> Int:
    var copies = abs(width)
    var groups = n // copies
    var target = key(i, groups)
    if -groups <= target < groups and (target + groups) % 2 == 0:
        return copies
    return 0


def query[known: Bool](i: Int, n: Int, width: Int) -> Int:
    var target = key(i, n // abs(width))
    var view = pattern(n, width)
    comptime if known:
        return _count_equal(view, target)
    else:
        # An opaque projection loses every fact while returning identical data.
        return _count_equal(_MapView[type_of(view), Int, identity[Int]](view^), target)
