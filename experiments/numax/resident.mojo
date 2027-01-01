"""Numerical jobs with runtime extents keep their shape and zip rules."""

from max.gpu.host import DeviceContext
from numax.core import FloatLike
from numax.core.tensor import Static, empty_dyn
from fp.numax import indexed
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


def check(ctx: DeviceContext.Unknown) raises:
    numerical(ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
