"""Check interactions between logical tensor views, columns and consumers."""

from fp.numax import indexed
from layout import TileTensor
from layout.layout import Layout
from std.utils.coord import Coord
from numax.core import TensorView
from fp.arrays import Above, stage
from max.gpu.host import DeviceContext
from numax.core.tensor import Static, empty_dyn
from std.sys.compile import optimization_level
from std.testing import assert_equal, assert_true
from coordinate_jobs import advance, shift, adjust
from view_jobs import accepts


def ratio(var x: Int32) -> Int32:
    return 12 // x


def times_two(var x: Int32) -> Int32:
    return x * 2


def views(ctx: DeviceContext.Unknown) raises:
    var level = Int(optimization_level) if ctx.api() == "metal" else 3
    var x = Static[.int32, 2, 3]([1, 0, 3, 4, 0, -1], ctx)
    var y = Static[.int32, 3, 2]([1, 2, 3, 4, 5, 6], ctx)
    var z = indexed().transpose().zip_with[shift](indexed[1]())
    assert_equal(z.run(x, y).to_host(), [Int32(0), 2, -3, -4, -2, -7])
    var rejected = False
    try:
        _ = z.run(x, x)
    except e:
        rejected = "equal tensor shapes" in String(e)
    assert_true(rejected)
    var (l, r) = indexed().transpose().fork(stage[adjust](), stage[times_two]()).run(x)
    assert_equal(l.dim_at(0), 3)
    assert_equal(r.to_host(), [Int32(2), 8, 0, 0, 6, -2])
    var dest = Static[.int32, 3, 2](ctx)
    indexed().transpose().run_into(dest, x)
    assert_equal(dest.to_host(), [Int32(1), 4, 0, 0, 3, -1])
    rejected = False
    try:
        indexed().transpose().run_into(dest, y)
    except e:
        rejected = "equal tensor shapes" in String(e)
    assert_true(rejected)
    assert_equal(dest.to_host(), [Int32(1), 4, 0, 0, 3, -1])
    var positive = indexed().transpose().filter[accepts]().map[ratio]()
    var packed = positive^.compact(axis=1).run(x)
    assert_equal(packed.values().to_host(), [Int32(12), 3, 4])
    assert_equal(packed.ends().to_host(), [Int32(2), 2, 3])
    var some = indexed().transpose().any[accepts](axis=1)
    assert_equal(some.run(x).to_host(), [Int32(1), 0, 1])
    var every = indexed().transpose().all[accepts](axis=1)
    assert_equal(every.run(x).to_host(), [Int32(1), 0, 0])
    if level >= 1:
        var guarded_sum = indexed().transpose().filter[accepts]().map[ratio]().sum(axis=1)
        assert_equal(guarded_sum.run(x).to_host(), [Int32(15), 0, 4])
        var counts = indexed().transpose().filter[accepts]().count(axis=0)
        assert_equal(counts.run(x).to_host(), [Int32(2), 1])
    if level >= 2:
        var a = Static[.float32, 2, 3]([1, 2, 3, 5, 6, 7], ctx)
        var mean = indexed().transpose().mean(axis=1)
        assert_equal(mean.run(a).to_host(), [Float32(3), 4, 5])
        var (m, v) = indexed().transpose().mean_variance(axis=1).run(a)
        assert_equal(m.to_host(), [Float32(3), 4, 5])
        assert_equal(v.to_host(), [Float32(4), 4, 4])
        assert_equal(indexed().transpose().product(axis=1).run(a).to_host(), [Float32(5), 12, 21])
        assert_equal(indexed().transpose().minimum(axis=1).run(a).to_host(), [Float32(1), 2, 3])
        assert_equal(indexed().transpose().maximum(axis=1).run(a).to_host(), [Float32(5), 6, 7])
        if level >= 3:
            var guarded_mean = indexed().transpose().filter(Above(Float32(2))).mean(axis=1)
            assert_equal(guarded_mean.run(a).to_host(), [Float32(5), 6, 5])
    if level >= 3:
        var (flags, hits) = indexed().transpose().filter[accepts]().first(axis=1).run(x)
        assert_equal(flags.to_host(), [Int32(1), 0, 1])
        assert_equal(hits.to_host(), [Int32(1), 0, 3])
        assert_equal(indexed().transpose().last(axis=0).run(x)[1].to_host(), [Int32(3), -1])
        var seeds = Static[.int32, 3]([9, 8, 7], ctx)
        var (ends, visits) = indexed().transpose().scan[advance, True](axis=1).run(seeds, x)
        assert_equal(ends.to_host(), [Int32(14), 8, 9])
        assert_equal(visits.dim_at(0), 3)
        assert_equal(visits.to_host(), [Int32(13), 9, 8, 8, 6, 7])
        var padded = TensorView(TileTensor(x.tile().unsafe_ptr(), Layout(Coord(2, 2), Coord(3, 1))), ctx)
        var initial = Static[.int32, 2]([1, 2], ctx)
        var (sums, _) = indexed().transpose().scan[advance]().run(initial, padded)
        assert_equal(sums.to_host(), [Int32(6), 2])
        var zero = empty_dyn[.int32, 2](0, 3, ctx=ctx)
        var (same, none) = indexed().transpose().scan[advance]().run(seeds, zero)
        assert_equal(same.to_host(), seeds.to_host())
        assert_equal(none.dim_at(0), 3)
        assert_equal(none.dim_at(1), 0)


def check(ctx: DeviceContext.Unknown) raises:
    views(ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
