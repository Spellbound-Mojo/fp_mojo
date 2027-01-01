"""Check stable partitions and variable-length consumers on the input context."""

from max.gpu.host import DeviceContext
from numax.core.tensor import Static, empty_dyn
from fp.arrays import Above, stage
from fp.data import Result, Ok, Err
from fp.numax import indexed
from std.testing import assert_equal, assert_true


def segments(ctx: DeviceContext.Unknown) raises:
    from fp.numax._segments import _runs
    var x = Static[.int32, 7]([4, 4, 2, 4, 5, 5, 5], ctx)
    var (keys, lengths) = _runs(x)
    assert_equal(keys.to_host(), [Int32(4), 2, 4, 5])
    assert_equal(lengths.to_host(), [Int64(2), 1, 1, 3])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    var (a, b) = _runs(empty)
    assert_equal(a.size() + b.size(), 0)
    var equal = empty_dyn[.int32, 1](1031, ctx=ctx)
    var (c, d) = _runs(equal)
    assert_equal(c.to_host(), [Int32(0)])
    assert_equal(d.to_host(), [Int64(1031)])


def groups(ctx: DeviceContext.Unknown) raises:
    from fp.numax._segments import _group
    from coordinate_jobs import total
    from std.sys.compile import optimization_level
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        return
    var x = Static[.int32, 7]([4, 4, 2, 4, 5, 5, 5], ctx)
    var y = Static[.int32, 7]([1, 2, 3, 4, 5, 6, 7], ctx)
    var (keys, sums) = _group[total](x, y)
    assert_equal(keys.to_host(), [Int32(4), 2, 5])
    assert_equal(sums.to_host(), [Int32(7), 3, 18])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    var (a, b) = _group[total](empty, empty)
    assert_equal(a.size() + b.size(), 0)


def route(var x: Int32) -> Result[Int64, Int32]:
    if x > 0:
        return Ok(Int64(x))
    return Err(x)


def check(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 4]([-1, 3, 0, 7], ctx)
    var (yes, no) = indexed().partition(Above(Int32(0))).run(x)
    assert_equal(yes.to_host(), [Int32(3), 7])
    assert_equal(no.to_host(), [Int32(-1), 0])
    var (ok, err) = indexed().partition_map[route]().run(x)
    assert_equal(ok.to_host(), [Int64(3), 7])
    assert_equal(err.to_host(), [Int32(-1), 0])
    groups(ctx)
    segments(ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
