"""One host and device workload over the checked suffix of two ranges."""

from std.testing import assert_equal
from bench_algebra import mix
from fp.iteration import collect_list
from fp.iteration._views import _Reindexed, _Stride
from support.views import _MapView, _Repetitions, _gather, _repeat_unchecked, _reverse, _slice_unchecked
from indexed_pairs import Inputs, Pairs, indexed_sum


comptime Mapped = _MapView[Pairs, Int, mix]
comptime Sampled = _Reindexed[_Reindexed[Mapped, _Stride], _Stride]
comptime Pattern = _Reindexed[Sampled, _Repetitions[False]]


def sampled(var view: Pairs) -> Sampled:
    # The full interval and positive stride are valid even for an empty view.
    var n = len(view)
    return _reverse(_slice_unchecked(Mapped(view^), 0, n, 2))


def pattern(var view: Pairs) -> Pattern:
    # Inputs.view bounds n by Limit. Two cycles of ceil(n/2) fit in Int.
    return _repeat_unchecked[False](sampled(view^), 2)


def picks(n: Int) -> List[Int]:
    var ids = List[Int](capacity=n)
    for i in range(n):
        ids.append((17 * (i // 2)) % (n + n % 2))
    return ids^


def original_position(n: Int, i: Int) -> Int:
    # Independent reference, counting even positions back from the last one.
    var last = (n - 1) // 2
    return 2 * (last - i % (last + 1))


def check_pattern(data: Inputs, expected: List[Int], ids: List[Int]) raises -> List[Int]:
    var n = len(expected)
    var source = pattern(data.view())
    assert_equal(len(source), n + n % 2)
    for i in range(len(source)):
        assert_equal(source[i], mix(expected[original_position(n, i)]))
    var gathered = _gather(source^, Span(ids))
    var wanted = List[Int](capacity=len(ids))
    var total = 0
    for i in ids:
        var value = mix(expected[original_position(n, i)])
        wanted.append(value)
        total += value
    assert_equal(indexed_sum(gathered), total)
    assert_equal(collect_list(gathered^._cursor()), wanted)
    return wanted^
