"""Check the native storage boundary on the input context."""

from max.gpu.host import DeviceContext
from numax.core.tensor import Static, empty_dyn
from fp.numax import indexed
from fp.iteration import minimum, maximum
from fp.arrays import Above, stage
from coordinate_jobs import total
from std.testing import assert_equal, assert_true
from std.sys.compile import optimization_level
from segment_jobs import route


def keep(var x: Int32) -> Optional[Int32]:
    return Optional(x) if x <= 0 else Optional[Int32]()


def emit(var carry: Int32, var item: Int32) -> Tuple[Int32, Optional[Int32]]:
    return (carry + item, keep(item))


def check(ctx: DeviceContext.Unknown) raises:
    from layout import TileTensor
    from layout.layout import Layout
    from std.utils.coord import Coord
    from numax.core import TensorView
    var owner = Static[.int32, 2, 3]([1, 2, 100, 3, 4, 200], ctx)
    var padded = TensorView(TileTensor(owner.tile().unsafe_ptr(), Layout(Coord(2, 2), Coord(3, 1))), ctx)
    assert_equal(indexed().reverse(axis=0).run(padded).to_host(), [Int32(3), 4, 1, 2])
    assert_equal(indexed().transpose().run(padded).to_host(), [Int32(1), 3, 2, 4])
    from composed_jobs import label
    var numbered = indexed().map_with_index[label]().flatten().run(padded)
    assert_equal(numbered.to_host(), [Int32(1), 12, 23, 34])
    packs(ctx)
    var x = Static[.int32, 4]([-1, 0, 3, 5], ctx)
    var (tag, value) = indexed().map[keep]().run(x)
    assert_equal(tag.to_host(), [Int32(1), 1, 0, 0])
    assert_equal(value.to_host(), [Int32(-1), 0, 0, 0])
    var both = indexed().fork(stage[keep](), stage[route]())
    var ((valid, raw), (success, positive, negative)) = both.run(owner)
    assert_equal(valid.to_host(), [Int32(0), 0, 0, 0, 0, 0])
    assert_equal(raw.dim_at(0), 2)
    assert_equal(success.to_host(), [Int32(1), 1, 1, 1, 1, 1])
    assert_equal(positive.to_host(), [Int64(1), 2, 100, 3, 4, 200])
    assert_equal(negative.dim_at(1), 3)
    var (ok, a, b) = indexed().map[route]().run(x)
    assert_equal(ok.to_host(), [Int32(0), 0, 1, 1])
    assert_equal(a.to_host(), [Int64(0), 0, 3, 5])
    assert_equal(b.to_host(), [Int32(-1), 0, 0, 0])
    var dst = (ok^, a^, b^)
    var other = Static[.int32, 4]([2, -3, 0, 4], ctx)
    indexed().map[route]().run_into(dst, other)
    assert_equal(dst[0].to_host(), [Int32(1), 0, 0, 1])
    assert_equal(dst[1].to_host(), [Int64(2), 0, 0, 4])
    assert_equal(dst[2].to_host(), [Int32(0), -3, 0, 0])
    var out = (tag^, value^)
    indexed().map[keep]().run_into(out, other)
    assert_equal(out[0].to_host(), [Int32(0), 1, 1, 0])
    var short = (Static[.int32, 4]([8, 8, 8, 8], ctx), Static[.int64, 4](ctx), Static[.int32, 3](ctx))
    var rejected = False
    try:
        indexed().map[route]().run_into(short, x)
    except:
        rejected = True
    assert_true(rejected)
    assert_equal(short[0].to_host(), [Int32(8), 8, 8, 8])
    var base = Static[.int32, 4]([9, 9, 9, 9], ctx)
    var alias = (TensorView(base.tile(), ctx), Static[.int64, 4](ctx), TensorView(base.tile(), ctx))
    rejected = False
    try:
        indexed().map[route]().run_into(alias, x)
    except:
        rejected = True
    assert_true(rejected)
    assert_equal(base.to_host(), [Int32(9), 9, 9, 9])
    var source = (TensorView(base.tile(), ctx), Static[.int64, 4](ctx), TensorView(x.tile(), ctx))
    rejected = False
    try:
        indexed().map[route]().run_into(source, TensorView(x.tile(), ctx))
    except:
        rejected = True
    assert_true(rejected)
    assert_equal(base.to_host(), [Int32(9), 9, 9, 9])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    var failed = Static[.int32, 2]([0, -2], ctx)
    var (no, _, errs) = indexed().map[route]().run(failed)
    assert_equal(no.to_host(), [Int32(0), 0])
    assert_equal(errs.to_host(), [Int32(0), -2])
    var (flags, good, errors) = indexed().map[route]().run(empty)
    assert_equal(flags.size() + good.size() + errors.size(), 0)
    if ctx.api() != "metal" or Int(optimization_level) >= 3:
        folds(ctx)
        var seeds = Static[.int32, 2]([4, 7], ctx)
        var (final, (valid, values)) = indexed().scan[emit](2).run(seeds, x)
        assert_equal(final.to_host(), [Int32(3), 15])
        assert_equal(valid.to_host(), [Int32(1), 1, 0, 0])
        assert_equal(values.to_host(), [Int32(-1), 0, 0, 0])


def routed() -> type_of(total().map(route)):
    return total().map(route)


def bounds() -> type_of(minimum[Int32]() & maximum[Int32]()):
    return minimum[Int32]() & maximum[Int32]()


def folds(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [-1, 0, 3, 5]
    var x = Static[.int32, 4]([-1, 0, 3, 5], ctx)
    var job = indexed().filter(Above(Int32(-1))).fold[bounds]()
    var expected = job.run(xs)
    assert_equal(expected[0], Optional(Int32(0)))
    assert_equal(expected[1], Optional(Int32(5)))
    assert_equal(job.run(x), expected)
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_equal(indexed().fold[minimum[Int32]]().run(empty), Optional[Int32]())
    var blank = empty_dyn[.int32, 2](2, 0, ctx=ctx)
    var (absent, _) = indexed().last(axis=1).run(blank)
    assert_equal(absent.to_host(), [Int32(0), 0])
    assert_true(indexed().fold[routed]().run(x).is_ok())
    assert_true(not indexed().fold[routed]().run(empty).is_ok())
    var m = Static[.int32, 2, 2]([-1, 0, 3, 5], ctx)
    var (found, first) = indexed().filter(Above(Int32(-1))).first(axis=1).run(m)
    assert_equal(found.to_host(), [Int32(1), 1])
    assert_equal(first.to_host(), [Int32(0), 3])
    var (ok, last) = indexed().filter_map[keep]().last(axis=1).run(m)
    assert_equal(ok.to_host(), [Int32(1), 0])
    assert_equal(last.to_host(), [Int32(0), 0])
    var (valid, top) = indexed().first(axis=0).run(m)
    assert_equal(valid.to_host(), [Int32(1), 1])
    assert_equal(top.to_host(), [Int32(-1), 0])
    var ((_, lo), (_, hi)) = indexed().fold_rows[bounds](axis=0).run(m)
    assert_equal(lo.to_host(), [Int32(-1), 0])
    assert_equal(hi.to_host(), [Int32(3), 5])


def packs(ctx: DeviceContext.Unknown) raises:
    from segment_jobs import first_pair
    var x = Static[.int32, 2, 3, 2]([0, 2, -3, 4, -5, 6, 7, 0, 9, -1, -11, 0], ctx)
    var query = indexed().filter(Above(Int32(0)))
    var packed = query^.compact(axis=1).run(x)
    assert_equal(packed.ends().to_host(), [Int32(0), 3, 5, 5])
    assert_equal(packed.values().to_host(), [Int32(2), 4, 6, 7, 9])
    var empty = empty_dyn[.int32, 2](2, 0, ctx=ctx)
    var zero = indexed().filter(Above(Int32(0))).compact(axis=1).run(empty)
    assert_equal(zero.ends().to_host(), [Int32(0), 0])
    assert_equal(zero.values().size(), 0)
    var none = indexed().filter(Above(Int32(0))).compact(axis=0).run(empty)
    assert_equal(none.ends().size(), 0)
    var m = Static[.int32, 2, 3]([1, 0, 3, 4, -1, 6], ctx)
    var columns = indexed().filter(Above(Int32(0))).compact(axis=0).run(m)
    assert_equal(columns.ends().to_host(), [Int32(2), 2, 4])
    assert_equal(columns.values().to_host(), [Int32(1), 4, 3, 6])
    var empty_columns = indexed().filter(Above(Int32(9))).compact(axis=0).run(m)
    assert_equal(empty_columns.ends().to_host(), [Int32(0), 0, 0])
    assert_equal(empty_columns.values().size(), 0)
    var all_rows = indexed().filter(Above(Int32(-10))).compact(axis=1).run(m)
    assert_equal(all_rows.ends().to_host(), [Int32(3), 6])
    assert_equal(all_rows.values().to_host(), m.to_host())
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        var refused = False
        try:
            _ = packed.fold[total]()
        except e:
            refused = "-O3" in String(e)
        assert_true(refused)
    else:
        assert_equal(packed.fold[total]().to_host(), [Int32(0), 12, 16, 0])
        assert_equal(packed.fold[first_pair]().to_host(), [Int32(0), 6, 16, 0])
        var ((has, lo), (_, hi)) = packed.fold[bounds]()
        assert_equal(has.to_host(), [Int32(0), 1, 1, 0])
        assert_equal(lo.to_host(), [Int32(0), 2, 7, 0])
        assert_equal(hi.to_host(), [Int32(0), 6, 9, 0])
        assert_equal(zero.fold[total]().to_host(), [Int32(0), 0])


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
