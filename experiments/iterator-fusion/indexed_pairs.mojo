"""One bounded integer workload for ordered, indexed and device execution."""

from std.iter import next
from std.testing import assert_equal, assert_true
from bench_fusion import combine
from fp.control import fori_loop
from fp.algebra import IntSumMonoid
from fp.iteration._sources import _IndexedView
from fp.iteration._view_terminals import _indexed_combine
from fp.iteration._views import _RangePairs, _range_pairs, _pair_window
from fp.iteration import collect_list, iterated


comptime Pairs = _RangePairs[Int, combine]
comptime pairs = _range_pairs[Int, combine]
comptime window = _pair_window[Int, combine]
comptime Limit = 1 << 20


@fieldwise_init
struct Inputs(Copyable):
    var left: Int
    var n: Int
    var right: Int
    var m: Int
    var consumed: Int

    def view(self) raises -> Pairs:
        # With these bounds every XOR fits in 23 signed bits. Any grouping
        # of up to 2^20 such terms is exact in Int64, including mixed signs.
        assert_true(-Limit <= self.left <= Limit and -Limit <= self.right <= Limit)
        assert_true(0 <= self.n <= Limit and 0 <= self.m <= Limit)
        return pairs(self.left, self.left + self.n, self.right, self.right + self.m,
                     consumed=self.consumed)


def cases() -> List[Inputs]:
    return [
        Inputs(7, 0, -3, 5, 0), Inputs(-8, 4, 0, 0, 0), Inputs(7, 1, 9, 1, 0),
        Inputs(-5, 8, 13, 5, 5), Inputs(3, 31, -11, 48, 0), Inputs(-4, 35, 2, 34, 2),
        Inputs(-29, 40, 3, 36, 3), Inputs(20, 71, -71, 70, 5),
        Inputs(11, 127, -43, 129, 0), Inputs(-5, 128, 9, 129, 0),
        Inputs(1, 131, 0, 129, 0), Inputs(-23, 4097, 27, 5000, 0),
        Inputs(17, Limit, 0, Limit, 0),
    ]


def indexed_sum[V: _IndexedView](view: V) -> Int where V.Element == Int:
    return _indexed_combine[IntSumMonoid](view)


def check_host(data: Inputs, view: Pairs) raises -> List[Int]:
    var expected = List[Int]()
    var total = 0
    var zipped = iterated(range(data.left, data.left + data.n)).zip_with(
        range(data.right, data.right + data.m), combine
    )
    for i in range(min(data.n, data.m)):
        var value = combine(data.left + i, data.right + i)
        if i < data.consumed:
            assert_equal(next(zipped), value)
        else:
            expected.append(value)
            total += value
    assert_equal(len(view), len(expected))
    assert_equal(collect_list(zipped^), expected)
    def emit(var i: Int, var outputs: List[Int]) {ref view} -> List[Int]:
        outputs.append(view[i])
        return outputs^
    var actual = fori_loop(0, len(view), emit, List[Int](capacity=len(view)))
    assert_equal(actual, expected)
    assert_equal(indexed_sum(view), total)
    return expected^
