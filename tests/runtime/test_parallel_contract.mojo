"""Parallel admission leaves ordinary folds' native errors and order intact."""

from std.testing import assert_equal, assert_true
from fp.algebra import BoolAllMonoid, SIMDSumMonoid, Monoid
from fp.algebra._parallel import _ParallelMonoid, _check_parallel
from fp.iteration._views import _SpanView
from fp.algebra._parallel_product import _ParallelProduct
from fp.iteration._view_terminals import _indexed_combine


struct AllExecution(_ParallelMonoid):
    comptime Algebra = BoolAllMonoid


struct Checked(Monoid):
    comptime Value = Int64
    comptime Error = Int

    @staticmethod
    def empty() -> Int64:
        return 0

    @staticmethod
    def combine(var left: Int64, var right: Int64) raises Int -> Int64:
        if right < 0:
            raise Int(right)
        return left + right


def main() raises:
    _check_parallel[AllExecution]()
    comptime Pair = _ParallelProduct[AllExecution, AllExecution]
    _check_parallel[Pair]()
    assert_equal(Pair.Algebra.empty(), (True, True))
    assert_equal(Pair.Algebra.combine((True, True), (False, True)), (False, True))
    var empty = List[Bool]()
    assert_equal(_indexed_combine[BoolAllMonoid](_SpanView(Span(empty))), True)
    var values: List[Float64] = [1e16, 1, -1e16, 1]
    # The ordered floating fold returns 1; pairing adjacent terms gives 0.
    assert_equal(_indexed_combine[SIMDSumMonoid[.float64, 1]](_SpanView(Span(values))), Float64(1))
    var checked: List[Int64] = [2, -3, -4]
    var failed = False
    try:
        _ = _indexed_combine[Checked](_SpanView(Span(checked)))
    except e:
        comptime assert type_of(e) == Int
        assert_equal(e, -3)
        failed = True
    assert_true(failed)
