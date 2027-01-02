"""Check changes of logical sequence on host lists, spans and tensor views."""

from max.gpu.host import DeviceContext
from numax.core.tensor import Static, asarray, empty_dyn
from fp.arrays import Above, stage, add
from fp.numax import indexed
from std.testing import assert_equal, assert_true
from composed_jobs import label, subtract, widen
from coordinate_jobs import ratio
from ordered import First
from fp.arrays import ParallelMonoid
from fp.algebra import ProductMonoid, SIMDSumMonoid


def selected(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [0, 3, -1, 5, 6]
    var x = asarray(Span(xs), ctx)
    var query = indexed().filter(Above(Int32(0))).map[ratio]()
    var job = query^.then(indexed().drop(1).take(2).map_with_index[label]())
    assert_equal(job.run(xs), [Int32(12), 20])
    assert_equal(job.run(Span(xs)), job.run(xs))
    assert_equal(job.run(x).to_host(), job.run(xs))
    var ys: List[Int32] = [1, 5]
    var y = asarray(Span(ys), ctx)
    var zip = indexed().filter(Above(Int32(0))).then(indexed().zip_with[subtract](indexed[1]()))
    assert_equal(zip.run(x, y).to_host(), [Int32(2), 0])
    assert_equal(zip.run(x, y).to_host(), zip.run(xs, ys))
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_equal(job.run(empty).size(), 0)
    var none = indexed().filter(Above(Int32.max)).map[ratio]().then(indexed().take(5))
    assert_equal(none.run(x).size(), 0)
    var invalid = indexed().filter(Above(Int32.max)).then(indexed().slice(0, 1))
    var refused = False
    try:
        _ = invalid.run(x)
    except:
        refused = True
    assert_true(refused)
    var sliced = indexed().filter(Above(Int32(0))).then(indexed().slice(0, 3, 2))
    assert_equal(sliced.run(x).to_host(), [Int32(3), 6])
    var one = Static[.int32, 1]([1], ctx)
    assert_equal(zip.run(x, one).to_host(), [Int32(2)])
    assert_equal(zip.run(x, empty).size(), 0)
    if ctx.api() != "cpu":
        var mixed = False
        try:
            _ = zip.run(x, Static[.int32, 1]([1]))
        except:
            mixed = True
        assert_true(mixed)
    from layout import TileTensor
    from layout.layout import Layout
    from std.utils.coord import Coord
    from numax.core import TensorView
    var tile = x.tile()
    var stride = TensorView(TileTensor(tile.unsafe_ptr(), Layout(Coord(3), Coord(2))), ctx)
    var reversed = indexed().drop(1).reverse(axis=0).run(stride)
    assert_equal(reversed.to_host(), [Int32(6), -1])
    assert_equal(indexed().last().run(stride).value(), 6)
    assert_equal(indexed().filter(Above(Int32(-2))).then(indexed().drop(1)).run(stride).to_host(), [Int32(-1), 6])
    assert_equal(indexed().filter(Above(Int32(0))).then(indexed().sum()).run(x), 14)


def branched[store: Bool](ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [4, -1, 8, 2]
    var x = asarray(Span(xs), ctx)
    var pair = indexed().fork[store](stage[widen](), add(Int32(3)))
    var job = indexed().filter(Above(Int32(2))).then(pair^)
    var (a, b) = job.run(x)
    var (left, right) = job.run(xs)
    assert_equal(a.to_host(), left)
    assert_equal(b.to_host(), right)
    assert_equal(left, [Int64(8), 16])
    assert_equal(right, [Int32(7), 11])


def accumulate(var carry: Int32, var item: Int32) -> Tuple[Int32, Int32]:
    return (carry + item, carry)


def axes(ctx: DeviceContext.Unknown) raises:
    from ordered import Add
    from coordinate_jobs import total
    from std.sys.compile import optimization_level
    var x = Static[.int32, 2, 3]([1, 2, 3, 4, 5, 6], ctx)
    var seed = Static[.int32, 3]([10, 20, 30], ctx)
    var prefix = indexed().prefix[Add](axis=0)
    var (sums, incl) = prefix.run(x)
    assert_equal(sums.to_host(), [Int32(5), 7, 9])
    assert_equal(incl.to_host(), [Int32(1), 2, 3, 5, 7, 9])
    assert_equal(incl.dim_at(0), 2)
    assert_equal(incl.dim_at(1), 3)
    var back = indexed().prefix[Add, True, True](axis=0)
    var (_, excl) = back.run(x)
    assert_equal(excl.to_host(), [Int32(4), 5, 6, 0, 0, 0])
    var zero = empty_dyn[.int32, 2](0, 3, ctx=ctx)
    var (empty, out) = prefix.run(zero)
    assert_equal(empty.to_host(), [Int32(0), 0, 0])
    assert_equal(out.dim_at(1), 3)
    var invalid = False
    try:
        _ = indexed().prefix[Add](axis=2).run(x)
    except:
        invalid = True
    assert_true(invalid)
    var tall = empty_dyn[.int32, 2](1031, 2, ctx=ctx)
    var (long_totals, long_values) = indexed().map(add(Int32(1))).prefix[Add](axis=0).run(tall)
    assert_equal(long_totals.to_host(), [Int32(1031), 1031])
    var values_host = long_values.to_host()
    for i in range(2062):
        assert_equal(values_host[i], Int32(i // 2 + 1))
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        return
    var (final, values) = indexed().scan[accumulate](axis=0).run(seed, x)
    assert_equal(values.to_host(), [Int32(10), 20, 30, 11, 22, 33])
    assert_equal(final.to_host(), [Int32(15), 27, 39])
    assert_equal(indexed().fold_rows[total](axis=0).run(x).to_host(), sums.to_host())
    var (g, _) = indexed().filter(Above(Int32(2))).prefix[Add](axis=0).run(x)
    assert_equal(g.to_host(), [Int32(4), 5, 9])
    assert_equal(indexed().filter(Above(Int32(2))).fold_rows[total](axis=0).run(x).to_host(), g.to_host())
    from composed_jobs import advance
    var (end, _) = indexed().filter(Above(Int32(2))).scan[advance](axis=0).run(seed, x)
    assert_equal(end.to_host(), [Int32(14), 25, 39])


def pair(var x: Optional[Int32], var y: Optional[Int32]) -> Int32:
    return x.or_else(Int32(0)) + y.or_else(Int32(0))


def joining(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [1, 2, 3]
    var ys: List[Int32] = [7, 8]
    var x = asarray(Span(xs), ctx)
    var y = asarray(Span(ys), ctx)
    var job = indexed().drop(1).chain(indexed[1]()).slice(1, 4)
    assert_equal(job.run(x, y).to_host(), [Int32(3), 7, 8])
    assert_equal(job.run(xs, ys), job.run(x, y).to_host())
    var align = indexed().align_with[pair](indexed[1]())
    assert_equal(align.run(x, y).to_host(), [Int32(8), 10, 3])
    assert_equal(align.run(y, x).to_host(), align.run(ys, xs))
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_equal(align.run(x, empty).to_host(), xs)
    assert_equal(align.run(empty, y).to_host(), ys)
    assert_equal(align.run(empty, empty).size(), 0)


def square(var x: Int32) -> Int32:
    return x * x


def endpoints(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [0, -1, 5, 2, 7]
    var x = asarray(Span(xs), ctx)
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    var first = indexed().first()
    assert_equal(first.run(x).value(), 0)
    assert_equal(first.run(xs).value(), 0)
    assert_true(not first.run(empty))
    var ties = Static[.int32, 5]([3, -2, 4, 2, -4], ctx)
    assert_equal(indexed().min_by[square]().run(ties).value(), -2)
    assert_equal(indexed().max_by(stage[square]()).run(ties).value(), 4)
    assert_true(not indexed().max_by[square]().run(empty))
    var many = List[Int32](length=1031, fill=Int32(1))
    many[40] = 0
    many[999] = -9
    many[1000] = 9
    var long = asarray(Span(many), ctx)
    assert_equal(indexed().min_by[square]().run(long).value(), 0)
    assert_equal(indexed().max_by[square]().run(long).value(), -9)
    assert_true(indexed().is_empty().run(empty))
    assert_true(indexed().contains(Int32(0)).run(x))
    from std.sys.compile import optimization_level
    var count = indexed().count_where(Above(Int32(0)))
    if ctx.api() == "metal" and Int(optimization_level) < 1:
        var refused = False
        try:
            _ = count.run(x)
        except:
            refused = True
        assert_true(refused)
    else:
        assert_equal(count.run(x), 3)
    assert_equal(indexed().sum_by[widen]().run(x), 26)
    from ordered import Add
    assert_equal(indexed().fold_map[Add](add(Int32(1))).run(x), 18)
    var last = indexed().slice(1, 5, 2).map[widen]().last()
    assert_equal(last.run(x).value(), 4)
    assert_equal(last.run(Span(xs)).value(), 4)
    var found = indexed().filter(Above(Int32(0))).map[ratio]().find(Above(Int32(20)))
    assert_equal(found.run(x).value(), 30)
    assert_equal(found.run(xs).value(), 30)
    assert_true(not found.run(empty))


def both(var state: Tuple[Int32, Int64], var x: Int32) -> Tuple[Tuple[Int32, Int64], Tuple[Int64, Int32]]:
    var a = state[0] + x
    var b = state[1] + Int64(a)
    return ((a, b), (b, a))


def products(ctx: DeviceContext.Unknown) raises:
    from selection import expect_values
    from fp.functions import merge
    from std.sys.compile import optimization_level
    var x = Static[.int32, 4]([1, 2, 3, 4], ctx)
    var job = indexed().fork(merge(stage[widen](), add(Int32(1))), add(Int32(2)))
    var (pair, third) = job.run(x)
    var wide: List[Int64] = [Int64(2), 4, 6, 8]
    expect_values(pair[0].to_host(), wide)
    var plus_one: List[Int32] = [Int32(2), 3, 4, 5]
    expect_values(pair[1].to_host(), plus_one)
    var plus_two: List[Int32] = [Int32(3), 4, 5, 6]
    expect_values(third.to_host(), plus_two)
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        return
    var seeds = (Static[.int32, 2]([1, 2], ctx), Static[.int64, 2]([10, 20], ctx))
    var (final, emitted) = indexed().scan[both](2).run(seeds, x)
    var totals: List[Int32] = [Int32(4), 9]
    expect_values(final[0].to_host(), totals)
    var counts: List[Int64] = [Int64(16), 34]
    expect_values(final[1].to_host(), counts)
    var running: List[Int64] = [Int64(12), 16, 25, 34]
    expect_values(emitted[0].to_host(), running)
    var sums: List[Int32] = [Int32(2), 4, 5, 9]
    expect_values(emitted[1].to_host(), sums)
    var invalid = (Static[.int32, 2]([1, 2], ctx), Static[.int64, 1]([10], ctx))
    var refused = False
    try:
        _ = indexed().scan[both](2).run(invalid, x)
    except:
        refused = True
    assert_true(refused)
    var matrix = Static[.int32, 2, 2]([1, 2, 3, 4], ctx)
    var (reverse, trace) = indexed().scan[both, True](axis=0).run(seeds, matrix)
    var columns: List[Int32] = [5, 8]
    var log: List[Int32] = [5, 8, 4, 6]
    expect_values(reverse[0].to_host(), columns)
    expect_values(trace[1].to_host(), log)
    var zero = empty_dyn[.int32, 2](0, 2, ctx=ctx)
    var (untouched, empty) = indexed().scan[both](axis=0).run(seeds, zero)
    expect_values(untouched[1].to_host(), seeds[1].to_host())
    assert_equal(empty[0].dim_at(1), 2)


struct Product(ParallelMonoid):
    comptime Algebra = ProductMonoid[First, SIMDSumMonoid[.int64, 1]]


def fields(var x: Int32) -> Tuple[Int32, Int64]:
    return (x, Int64(x))


def summaries(ctx: DeviceContext.Unknown) raises:
    from selection import expect_values
    var x = Static[.int32, 4]([0, 3, 2, 1], ctx)
    var total = indexed().map[fields]().combine_all[Product]().run(x)
    assert_equal(total[0], 3)
    assert_equal(total[1], 6)
    var (totals, values) = indexed().map[fields]().prefix[Product](1).run(x)
    var heads: List[Int32] = [0, 3, 3, 3]
    var sums: List[Int64] = [0, 3, 5, 6]
    expect_values(values[0].to_host(), heads)
    expect_values(values[1].to_host(), sums)
    assert_equal(totals[0].size(), 1)
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    var none = indexed().map[fields]().combine_all[Product]().run(empty)
    assert_equal(none[0], 0)
    assert_equal(none[1], 0)
    var many = List[Int32](length=1031, fill=Int32(1))
    many[0] = 0
    many[1] = 2
    var large = asarray(Span(many), ctx)
    var (end, out) = indexed().map[fields]().prefix[Product](1).run(large)
    var expected_first: List[Int32] = [2]
    var expected_sum: List[Int64] = [1031]
    expect_values(end[0].to_host(), expected_first)
    expect_values(end[1].to_host(), expected_sum)
    assert_equal(out[0].size(), 1031)


def check(ctx: DeviceContext.Unknown) raises:
    summaries(ctx)
    products(ctx)
    endpoints(ctx)
    joining(ctx)
    axes(ctx)
    selected(ctx)
    branched[False](ctx)
    branched[True](ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
