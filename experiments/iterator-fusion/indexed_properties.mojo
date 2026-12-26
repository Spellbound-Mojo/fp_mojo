"""Integer frequency queries shared by host and device measurements."""

from fp.functions.pipeline import identity
from fp.iteration._sources import _IndexedView
from fp.iteration._selection import _Maximum, _Minimum, _Then
from fp.iteration._views import _MapView, _Stride, _repeat_unchecked
from fp.iteration._selection_views import _map_lanes
from fp.iteration._indexed_count import _count_equal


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


def clipped_counts(n: Int, width: Int) -> List[Int]:
    """Independent histogram of clamped values for keys from -3 through 3."""
    var result = List[Int](length=7, fill=0)
    # Each distinct input occurs abs(width) times in either direction.
    var groups = n // abs(width)
    for j in range(groups):
        var x = min(2, max(-2, 2 * j - groups))
        result[x + 3] += abs(width)
    return result^


def frequency[known: Bool, V: _IndexedView](var view: V, target: Int) -> Int where V.Element == Int:
    comptime if known:
        return _count_equal(view, target)
    else:
        # An opaque projection loses every fact while returning identical data.
        return _count_equal(_MapView[V, V.Element, identity[V.Element]](view^), target)


def query[known: Bool, clipped: Bool = False](i: Int, n: Int, width: Int) -> Int:
    var view = pattern(n, width)
    comptime if clipped:
        var clamp = _Then(_Maximum(Int(-2)), _Minimum(Int(2)))
        return frequency[known](_map_lanes(view^, clamp^), i % 7 - 3)
    else:
        return frequency[known](view^, key(i, n // abs(width)))
