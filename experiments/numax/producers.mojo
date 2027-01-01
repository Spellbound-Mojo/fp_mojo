"""Compare composed array jobs on lists and contiguous tensor inputs."""

from fp.algebra import Monoid
from fp.arrays import Above, ParallelMonoid, add, stage
from fp.functions import flow
from fp.numax import indexed
from max.gpu.host import DeviceContext
from numax.core.tensor import asarray
from std.testing import assert_equal, assert_true
from selection import ratio, Shift, expect_values
from ordered import Ordered


struct Greatest(Monoid):
    comptime Value = Int32

    @staticmethod
    def empty() -> Int32:
        return Int32.min

    @staticmethod
    def combine(var left: Int32, var right: Int32) -> Int32:
        return max(left, right)


struct OrderedMax(ParallelMonoid):
    comptime Algebra = Greatest


def widen(var x: Int32) -> Int64:
    return Int64(x) * 2


def check(ctx: DeviceContext.Unknown) raises:
    for n in [0, 1, 33, 1027]:
        var values = List[Int32](length=n, fill=0)
        for i in range(n):
            values[i] = Int32(i - 7)
        var x = asarray(Span(values), ctx)
        var offset = Int64(3 - n)
        var transform = flow(stage[widen](), Shift(offset))
        var job = indexed().map(transform^)
        var actual = job.run(x)
        assert_true(actual.context() == ctx)
        expect_values(actual.to_host(), rebind[List[Int64]](job.run(values)))
        var chain = indexed().map[widen]().map(add(offset))
        expect_values(chain.run(x).to_host(), actual.to_host())
        var total = chain^.sum()
        assert_equal(total.run(x), total.run(values))
        var shifted = indexed().map(add(Int32(7)))
        var first = shifted^.combine_all[Ordered]()
        assert_equal(first.run(x), Int32(1 if n > 1 else 0))

    for n in [0, 2, 5]:
        var raw: List[Int32] = [-1, 0, 3, 5, 10]
        var values = Span(raw)[:n]
        var x = asarray(values, ctx)
        var selected = indexed().filter(Above(Int32(0))).map[ratio]().sum()
        assert_equal(selected.run(x), Int64(76 if n == 5 else 0))
        var transform = flow(stage[ratio](), Shift(Int64(n)))
        var guarded = indexed().filter(Above(Int32(0))).map(transform^).sum()
        assert_equal(guarded.run(x), guarded.run(values))
        var first = indexed().filter(Above(Int32(0))).combine_all[Ordered]()
        assert_equal(first.run(x), Int32(3 if n == 5 else 0))

        var largest = indexed().filter(Above(Int32(0))).combine_all[OrderedMax]()
        assert_equal(largest.run(x), Int32(10) if n == 5 else Int32.min)
