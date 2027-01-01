"""Check logical coordinates and consumers with native host and device inputs."""

from max.gpu.host import DeviceContext
from numax.core.tensor import Static, asarray, empty_dyn
from fp.arrays import Plan, stage, add, Above
from fp.arrays._plan import _WithIndex
from fp.numax import indexed
from std.testing import assert_equal, assert_true
from std.sys.compile import optimization_level


def label(var i: Int, var x: Int32) -> Int32:
    return Int32(i) * 10 + x


def subtract(var x: Int32, var y: Int32) -> Int32:
    return x - y


def positions(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [6, 7, 8, 9, 10]
    var x = asarray(Span(xs), ctx)
    var after = Plan(_WithIndex(indexed().slice(1, 5, 2)._take(), stage[label]()))
    var expected: List[Int32] = [7, 19]
    assert_equal(after.run(xs), expected)
    assert_equal(after.run(Span(xs)), expected)
    assert_equal(after.run(x).to_host(), expected)
    var before = Plan(_WithIndex(indexed()._take(), stage[label]())).slice(1, 5, 2)
    assert_equal(before.run(x).to_host(), [Int32(17), 39])
    var ys: List[Int32] = [3, 1]
    var y = asarray(Span(ys), ctx)
    var zip = indexed().zip_with[subtract](indexed[1]())
    var both = Plan(_WithIndex(zip^._take(), stage[label]())).map(add(Int32(2)))
    assert_equal(both.run(xs, ys), [Int32(5), 18])
    assert_equal(both.run(x, y).to_host(), [Int32(5), 18])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_equal(both.run(x, empty).size(), 0)
    var matrix = Static[.int32, 2, 2]([1, 2, 3, 4], ctx)
    var tagged = Plan(_WithIndex(indexed()._take(), stage[label]()))
    assert_equal(tagged.run(matrix).to_host(), [Int32(1), 12, 23, 34])


def check(ctx: DeviceContext.Unknown) raises:
    positions(ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
