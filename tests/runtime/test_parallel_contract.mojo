"""Parallel admission leaves ordinary folds' native errors and order intact."""

from std.testing import assert_equal, assert_true
from fp.algebra import BoolAllMonoid, SIMDSumMonoid, Monoid
from fp.algebra._parallel import ParallelMonoid, _check_parallel
from fp.iteration._sources import _SpanView
from support.parallel import _ParallelProduct, _ParallelSegments
from fp.iteration._view_terminals import _indexed_combine


struct AllExecution(ParallelMonoid):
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
    # The right branch resets at a segment head. Regroup adjacent
    # intervals but never transpose them, even when the left commutes.
    comptime Report = _ParallelProduct[AllExecution, _ParallelSegments[AllExecution]]
    _check_parallel[Report]()
    comptime M = Report.Algebra
    var a = (True, (False, False))
    var b = (False, (True, True))
    var c = (True, (False, True))
    var expected = (False, (True, True))
    assert_equal(M.combine(M.combine(a, b), c), expected)
    assert_equal(M.combine(a, M.combine(b, c)), expected)
    assert_equal(M.combine(b, M.combine(a, c)), (False, (True, False)))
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
