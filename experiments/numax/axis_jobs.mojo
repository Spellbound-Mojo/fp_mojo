"""Check retained coordinates and original emission positions beyond two axes."""

from fp.arrays import Above
from fp.numax import indexed
from max.gpu.host import DeviceContext
from numax.core.tensor import Static, empty_dyn
from std.sys.compile import optimization_level
from std.utils.numerics import inf
from std.testing import assert_equal, assert_true
from composed_jobs import label
from coordinate_jobs import total, shift, advance
from ordered import Add


def large(var x: Float32) -> Bool:
    return x > 3


def check(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 2, 3, 2]([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12], ctx)
    var flipped = indexed().reverse(axis=1).run(x)
    assert_equal(flipped.to_host(), [Int32(5), 6, 3, 4, 1, 2, 11, 12, 9, 10, 7, 8])
    assert_equal(indexed().reverse(axis=1).run(flipped).to_host(), x.to_host())
    var original = indexed().map_with_index[label]().reverse(axis=2).run(x)
    assert_equal(original.to_host(), [Int32(12), 1, 34, 23, 56, 45, 78, 67, 100, 89, 122, 111])
    var refused_axis = False
    try:
        _ = indexed().reverse(axis=-1).run(x)
    except:
        refused_axis = True
    assert_true(refused_axis)
    var sums = indexed().combine_all[Add](axis=1).run(x)
    var rotated = indexed().permute(2, 0, 1).run(x)
    assert_equal(rotated.to_host(), [Int32(1), 3, 5, 7, 9, 11, 2, 4, 6, 8, 10, 12])
    assert_equal(rotated.dim_at(2), 3)
    var numbered = indexed().map_with_index[label]().permute(2, 0, 1).run(x)
    assert_equal(numbered.to_host(), [Int32(1), 23, 45, 67, 89, 111, 12, 34, 56, 78, 100, 122])
    var wrong_rank = False
    try:
        _ = indexed().permute(1, 0).run(x)
    except:
        wrong_rank = True
    assert_true(wrong_rank)
    assert_equal(indexed().permute(1, 2, 0).run(rotated).to_host(), x.to_host())
    for axes in [[0, 1, 1], [0, 3, 1], [0, -1, 1]]:
        var refused = False
        try:
            _ = indexed().permute(axes[0], axes[1], axes[2]).run(x)
        except:
            refused = True
        assert_true(refused)
    var level = Int(optimization_level) if ctx.api() == "metal" else 3
    if level == 3:
        var data = Static[.float32, 2, 3]([0, 4, 2, 1, 2, 3], ctx)
        var q = Above(Float32(0))
        var (avg, sample) = indexed().filter(q.copy()).mean_variance(axis=1, ddof=1).run(data)
        assert_equal(avg.to_host(), [Float32(3), 2])
        assert_equal(sample.to_host(), [Float32(2), 1])
        assert_equal(indexed().filter(q.copy()).mean(axis=0).run(data).to_host(), [Float32(1), 3, 2.5])
        assert_equal(indexed().filter(q.copy()).minimum(axis=1).run(data).to_host(), [Float32(2), 1])
        assert_equal(indexed().filter(q.copy()).maximum(axis=0).run(data).to_host(), [Float32(1), 4, 3])
        var refused = False
        try:
            _ = indexed().filter(q.copy()).mean_variance(axis=0, ddof=1).run(data)
        except:
            refused = True
        assert_true(refused)
        var zero = empty_dyn[.float32, 3](0, 2, 1, ctx=ctx)
        var (a, b) = indexed().filter[large]().mean_variance(axis=1).run(zero)
        assert_equal(a.size() + b.size(), 0)
        refused = False
        try:
            _ = indexed().filter[large]().minimum(axis=1).run(data)
        except e:
            refused = "accepted" in String(e)
        assert_true(refused)
        var infinities = Static[.float32, 1, 2]([0, inf[.float32]()], ctx)
        assert_equal(indexed().filter[large]().minimum(axis=1).run(infinities).to_host(), [inf[.float32]()])
    else:
        var refused = False
        try:
            _ = indexed().filter[large]().mean(axis=0).run(Static[.float32, 1, 1]([4], ctx))
        except e:
            refused = "-O3" in String(e)
        assert_true(refused)
    if level >= 1:
        assert_equal(indexed().sum(axis=1).run(x).to_host(), sums.to_host())
        assert_equal(indexed().filter(Above(Int32(6))).count(axis=2).run(x).to_host(), [Int32(0), 0, 0, 2, 2, 2])
    if level >= 2:
        var f = Static[.float32, 2, 2, 2]([1, 2, 3, 4, 5, 6, 7, 8], ctx)
        var (means, variances) = indexed().mean_variance(axis=1).run(f)
        assert_equal(means.to_host(), [Float32(2), 3, 6, 7])
        assert_equal(variances.to_host(), [Float32(1), 1, 1, 1])
        var product = indexed().filter[large]().product(axis=2).run(f)
        assert_equal(product.to_host(), [Float32(1), 4, 30, 56])
        assert_equal(indexed().filter[large]().sum(axis=1).run(f).to_host(), [Float32(0), 4, 12, 14])
        assert_equal(indexed().maximum(axis=0).run(f).to_host(), [Float32(5), 6, 7, 8])
    assert_equal(sums.to_host(), [Int32(9), 12, 27, 30])
    var sub = indexed().zip_with[shift](indexed[1]().broadcast(axis=1))
    var diff = sub.run(x, sums)
    var shaped = Static[.int32, 2, 2]([9, 12, 27, 30], ctx)
    assert_equal(sub.run(x, shaped).to_host(), diff.to_host())
    var swapped = Static[.int32, 1, 4](ctx)
    var wrong_shape = False
    try:
        _ = sub.run(x, swapped)
    except e:
        wrong_shape = "retained" in String(e)
    assert_true(wrong_shape)
    assert_equal(diff.to_host(), [Int32(-8), -10, -6, -8, -4, -6, -20, -22, -18, -20, -16, -18])
    var (t, y) = indexed().prefix[Add](axis=1).run(x)
    assert_equal(t.to_host(), sums.to_host())
    assert_equal(y.to_host(), [Int32(1), 2, 4, 6, 9, 12, 7, 8, 16, 18, 27, 30])
    assert_equal(y.dim_at(1), 3)
    var (_, z) = indexed().prefix[Add, True, True](axis=0).run(x)
    assert_equal(z.to_host(), [Int32(7), 8, 9, 10, 11, 12, 0, 0, 0, 0, 0, 0])
    var e = empty_dyn[.int32, 3](2, 0, 3, ctx=ctx)
    assert_equal(indexed().reverse(axis=1).run(e).size(), 0)
    var empty_order = indexed().permute(2, 0, 1).run(e)
    assert_equal(empty_order.dim_at(0), 3)
    assert_equal(empty_order.dim_at(2), 0)
    var wrong_extent = False
    try:
        _ = sub.run(e, sums)
    except:
        wrong_extent = True
    assert_true(wrong_extent)
    var (zeros, empty) = indexed().prefix[Add](axis=1).run(e)
    assert_equal(zeros.to_host(), [Int32(0), 0, 0, 0, 0, 0])
    assert_equal(empty.dim_at(2), 3)
    assert_equal(indexed().combine_all[Add](axis=0).run(e).size(), 0)
    if ctx.api() != "metal" or Int(optimization_level) >= 3:
        assert_equal(indexed().fold_rows[total](axis=2).run(x).to_host(), [Int32(3), 7, 11, 15, 19, 23])
        var (state, out) = indexed().scan[advance](axis=1).run(sums, x)
        assert_equal(state.to_host(), [Int32(18), 24, 54, 60])
        assert_equal(out.to_host(), [Int32(9), 12, 10, 14, 13, 18, 27, 30, 34, 38, 43, 48])
        assert_equal(out.dim_at(1), 3)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
