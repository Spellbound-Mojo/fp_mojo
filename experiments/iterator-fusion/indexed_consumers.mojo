"""A single ordered product shared by native iterators, indexed views and the T4."""

from std.testing import assert_equal
from fp.algebra import IntSumMonoid, OptionalMonoid, ProductMonoid
from fp.algebra._accumulation import _KeyedExtremum
from fp.iteration import fold_map, iterated
from fp.iteration._views import _Stride, _ZipView
from support.views import _MapView
from fp.iteration._view_terminals import _indexed_combine
from indexed_pairs import Inputs, Limit, Pairs, cases
from bench_fusion import combine


comptime Totals = ProductMonoid[IntSumMonoid, IntSumMonoid]
comptime Extremum[minimum: Bool] = OptionalMonoid[_KeyedExtremum[Int, Int, minimum]]
comptime Low = Extremum[True]
comptime High = Extremum[False]
comptime Summary = ProductMonoid[Totals, ProductMonoid[Low, High]]


def contribution(var x: Int) -> Totals.Value:
    return (x, 1)


def observe(var position: Int, var x: Int) -> Summary.Value:
    var hit = Optional((position, x))
    return (contribution(x), (hit.copy(), hit^))


def _observed(var item: Tuple[Int, Int]) -> Summary.Value:
    return observe(item[0], item[1])


def totals[indexed: Bool](var values: Pairs) -> Totals.Value:
    comptime if indexed:
        return _indexed_combine[Totals](_MapView[Pairs, Totals.Value, contribution](values^))
    else:
        return fold_map[Totals](values^._cursor(), contribution)


comptime Observations = _ZipView[_Stride, Pairs, Summary.Value, observe]


def observations(var values: Pairs) -> Observations:
    return Observations(_Stride(0, len(values), 1), values^)


def summarize[indexed: Bool](var values: Pairs) -> Summary.Value:
    comptime if indexed:
        return _indexed_combine[Summary](observations(values^))
    else:
        return iterated(values^._cursor()).enumerate().fold_map[Summary](_observed)


def reference(left: Int, right: Int, count: Int) -> Summary.Value:
    # Deliberately independent of the monoids and their tie handling.
    var total = 0
    var low = 0
    var high = 0
    var first_low = 0
    var first_high = 0
    for i in range(count):
        var x = combine(left + i, right + i)
        total += x
        if i == 0 or x < low:
            low = x
            first_low = i
        if i == 0 or high < x:
            high = x
            first_high = i
    if count == 0:
        return ((0, 0), (None, None))
    return ((total, count), (Optional((first_low, low)), Optional((first_high, high))))


def workloads() -> List[Inputs]:
    var inputs = cases()
    # Equal values in distinct warps and blocks. One case has a consumed prefix.
    inputs.append(Inputs(-20, 1030, -20, 1030, 5))
    inputs.append(Inputs(0, 1024, 1, 1024, 0))
    inputs.append(Inputs(0, Limit, 0, Limit, 0))
    return inputs^


def check(data: Inputs) raises -> Summary.Value:
    var n = min(data.n, data.m) - data.consumed
    var expected = reference(data.left + data.consumed, data.right + data.consumed, n)
    comptime for route in range(2):
        comptime indexed = route == 1
        assert_equal(totals[indexed](data.view()), expected[0])
        assert_equal(summarize[indexed](data.view()), expected)
    return expected^
