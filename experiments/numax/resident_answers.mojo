"""Keep answers on the producing context, including absence and present zero."""

from fp.arrays import Above, stage
from fp.numax import indexed
from max.gpu.host import DeviceContext
from numax.core.tensor import Static, empty_dyn
from std.sys.compile import optimization_level
from std.testing import assert_equal
from coordinate_jobs import shift
from destinations import squared
from ordered import Add


def check(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 4]([0, 3, 2, 0], ctx)
    var total = indexed().combine_all[Add]().run_resident(x)
    var shifted = indexed().zip_with[shift](indexed[1]().broadcast()).run(x, total)
    assert_equal(shifted.to_host(), [Int32(-5), -2, -3, -5])
    assert_equal(indexed().sum().run_resident(x).to_host(), [Int32(5)])
    assert_equal(indexed().count().run_resident(x).to_host(), [Int64(4)])
    assert_equal(indexed().contains(Int32(0)).run_resident(x).to_host(), [Int32(1)])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_equal(indexed().is_empty().run_resident(empty).to_host(), [Int32(1)])
    var (zero, z) = indexed().first().run_resident(x)
    assert_equal(zero.to_host(), [Int32(1)])
    assert_equal(z.to_host(), [Int32(0)])
    var (none, _) = indexed().last().run_resident(empty)
    assert_equal(none.to_host(), [Int32(0)])
    var (missing, _) = indexed().find(Above(Int32(5))).run_resident(x)
    assert_equal(missing.to_host(), [Int32(0)])
    from composed_jobs import positive_ratio
    var (hit, ratio) = indexed().find_map(stage[positive_ratio]()).run_resident(x)
    assert_equal(hit.to_host(), [Int32(1)])
    assert_equal(ratio.to_host(), [Float32(4)])
    from sequence_jobs import square
    var ties = Static[.int32, 3]([-3, 3, 2], ctx)
    var (won, winner) = indexed().max_by[square]().run_resident(ties)
    assert_equal(won.to_host(), [Int32(1)])
    assert_equal(winner.to_host(), [Int32(-3)])
    var maybe = indexed().reduce_optional[Add]()
    var (absent, _) = maybe.run_resident(empty)
    assert_equal(absent.to_host(), [Int32(0)])
    var (present, value) = maybe.run_resident(ties)
    assert_equal(present.to_host(), [Int32(1)])
    assert_equal(value.to_host(), [Int32(2)])
    assert_equal(indexed().all(Above(Int32(0))).run_resident(empty).to_host(), [Int32(1)])
    var level = Int(optimization_level) if ctx.api() == "metal" else 3
    if level >= 1:
        var count = indexed().filter(Above(Int32(0))).count()
        assert_equal(count.run_resident(x).to_host(), [Int32(2)])
        assert_equal(count.run_resident(empty).to_host(), [Int32(0)])
    if level >= 2:
        var f = Static[.float32, 2]([2, 3], ctx)
        assert_equal(indexed().map[squared]().sum().run_resident(f).to_host(), [Float32(13)])


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
