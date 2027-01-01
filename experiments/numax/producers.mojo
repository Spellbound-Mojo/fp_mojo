"""Compare composed array jobs on lists and contiguous tensor inputs."""

from fp.arrays import add, stage
from fp.functions import flow
from fp.numax import indexed
from max.gpu.host import DeviceContext
from numax.core.tensor import asarray
from std.testing import assert_equal, assert_true
from selection import Shift, expect_values
from ordered import Ordered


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
