"""Numerical jobs with runtime extents keep their shape and zip rules."""

from max.gpu.host import DeviceContext
from numax.core import FloatLike
from numax.core.tensor import Static, empty_dyn, asarray
from fp.numax import indexed
from std.sys.compile import optimization_level
from std.testing import assert_equal, assert_true


def twice[T: FloatLike](x: T) -> T:
    return x + x


def difference[T: FloatLike](x: T, y: T) -> T:
    return x - y


def numerical(ctx: DeviceContext.Unknown) raises:
    var x = Static[.float32, 2, 3]([1, 2, 3, 4, 5, 6], ctx).as_dynamic()
    var y = Static[.float32, 2, 3]([1, 3, 5, 1, 3, 5], ctx)
    var z = empty_dyn[.float32, 2](2, 3, ctx=ctx)
    var f = indexed().map[twice]()
    var pairs = f.zip_with[difference](indexed[1]())
    var expected: List[Float32] = [1, 1, 1, 7, 7, 7]
    var allocated = pairs.run(left=x, right=y)
    assert_equal(allocated.dim_at(0), 2)
    assert_equal(allocated.dim_at(1), 3)
    assert_equal(allocated.to_host(), expected)
    pairs.run_into(z, x, y)
    assert_equal(z.to_host(), expected)
    f.run_into(z, x)
    assert_equal(z.to_host(), [Float32(2), 4, 6, 8, 10, 12])
    var bound = f.map[difference](Float32(2))
    bound.run_into(z, x)
    assert_equal(z.to_host(), [Float32(0), 2, 4, 6, 8, 10])
    assert_equal(bound.run(x).to_host(), z.to_host())
    var swapped = empty_dyn[.float32, 2](3, 2, ctx=ctx)
    var rejected = False
    try:
        pairs.run_into(z, x, swapped)
    except e:
        rejected = "shape" in String(e)
    assert_true(rejected)
    assert_equal(z.to_host(), [Float32(0), 2, 4, 6, 8, 10])
    var empty = empty_dyn[.float32, 2](3, 0, ctx=ctx)
    assert_equal(pairs.run(empty, empty).size(), 0)


def shift(var x: Int32, var y: Int32) -> Int32:
    return x - y


def singleton(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [2, 4, 5]
    var scale: List[Int32] = [11]
    var x = asarray(Span(xs), ctx)
    var total = Static[.int32, 1](ctx)
    indexed().sum().run_into(total, x)
    var job = indexed().zip_with[shift](indexed[1]().broadcast())
    var expected: List[Int32] = [-9, -7, -6]
    assert_equal(job.run(xs, scale), expected)
    assert_equal(job.run(Span(xs), Span(scale)), expected)
    assert_equal(job.run(x, total).to_host(), expected)
    var empty = asarray(Span(xs)[:0], ctx)
    assert_equal(job.run(empty, total).size(), 0)
    var rejected = False
    try:
        _ = job.run(empty, x)
    except e:
        rejected = "exactly one" in String(e)
    assert_true(rejected)
    assert_equal(indexed().zip_with[shift](indexed[1]()).run(x, total).size(), 1)
    assert_equal(job^.sum().run(x, total), Int32(-22))


def axes(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 2, 3]([1, 2, 3, 4, 5, 6], ctx)
    var bad = False
    try:
        _ = indexed().sum(axis=2).run(x)
    except e:
        bad = "axis" in String(e)
    assert_true(bad)
    var empty = empty_dyn[.float32, 2](3, 0, ctx=ctx)
    assert_equal(indexed().sum(axis=0).run(empty).size(), 0)
    assert_equal(indexed().sum(axis=1).run(empty).to_host(), [Float32(0), 0, 0])
    if ctx.api() == "metal" and Int(optimization_level) < 1:
        bad = False
        try:
            _ = indexed().sum(axis=1).run(x)
        except e:
            bad = "-O1" in String(e)
        assert_true(bad)
        return
    assert_equal(indexed().sum(axis=1).run(x).to_host(), [Int32(6), 15])
    assert_equal(indexed().sum(axis=0).run(x).to_host(), [Int32(5), 7, 9])
    var y = Static[.float32, 2, 3]([1, 2, 3, 4, 5, 6], ctx).as_dynamic()
    assert_equal(indexed().sum(axis=0).run(y).to_host(), [Float32(5), 7, 9])
    assert_equal(indexed().sum(axis=1).run(y).to_host(), [Float32(6), 15])
    var diff = indexed().zip_with[shift](indexed[1]())
    assert_equal(diff^.sum(axis=1).run(x, x).to_host(), [Int32(0), 0])


def check(ctx: DeviceContext.Unknown) raises:
    numerical(ctx)
    singleton(ctx)
    axes(ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
