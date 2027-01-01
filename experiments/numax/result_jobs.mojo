"""Compare bound consumers with explicit selection on the original context."""

from fp.arrays import Above, stage
from fp.numax import indexed
from fp.iteration import sum
from max.gpu.host import DeviceContext
from numax.core.tensor import Static, asarray, empty_dyn
from std.testing import assert_equal, assert_true
from std.sys.compile import optimization_level
from segment_jobs import digit, length, emit
from ordered import First, first, Add
from fp.algebra import ProductMonoid
from fp.arrays import ParallelMonoid
from coordinate_jobs import advance, total, adjusted


def summary() -> type_of(sum[.int32, 1]() & sum[.int32, 1]().take(1)):
    return sum[.int32, 1]() & sum[.int32, 1]().take(1)


def selected(ctx: DeviceContext.Unknown) raises:
    from selection import expect_values
    products(ctx)
    parallel(ctx)
    var xs: List[Int32] = [0, 3, -1, 3, 2]
    var x = asarray(Span(xs), ctx)
    var p = Above(Int32(0))
    var second = indexed().drop(1).filter(Above(Int32(1)))
    var nested = indexed().filter(p.copy()).then(second^.then(indexed().last()))
    assert_equal(nested.run(x).value(), Int32(2))
    assert_equal(nested.run(xs).value(), Int32(2))
    var head = indexed().filter(p.copy()).then(indexed().filter(Above(Int32(2))).then(indexed().take(1)))
    assert_equal(head.run(x).to_host(), [Int32(3)])
    assert_equal(head.run(xs), [Int32(3)])
    var last = indexed().filter(p.copy()).then(indexed().last())
    assert_equal(last.run(x).value(), Int32(2))
    assert_equal(last.run(xs).value(), Int32(2))
    from composed_jobs import subtract
    from sequence_jobs import square, both as advance_pair
    var no = indexed().filter(Above(Int32.max)).then(indexed().first())
    assert_true(not no.run(x))
    assert_true(not no.run(Span(xs)))
    var yes = indexed().filter(p.copy()).then(indexed().contains(Int32(3)))
    assert_true(yes.run(x) and yes.run(xs))
    var extreme = indexed().filter(p.copy()).then(indexed().max_by[square]())
    assert_equal(extreme.run(x).value(), Int32(3))
    var dropped = indexed().filter(p.copy()).then(indexed().drop_while(Above(Int32(2))))
    assert_equal(dropped.run(x).to_host(), [Int32(2)])
    assert_equal(dropped.run(xs), [Int32(2)])
    var split = indexed().filter(p.copy()).then(indexed().partition(Above(Int32(2))))
    var (above, rest) = split.run(x)
    assert_equal(above.to_host(), [Int32(3), 3])
    assert_equal(rest.to_host(), [Int32(2)])
    var diff = indexed().zip_with[subtract](indexed[1]()).reduce_optional[Add]()
    var both = indexed().filter(p.copy()).then(diff^)
    var ys: List[Int32] = [1, 1]
    var inner = indexed().filter(Above(Int32(2))).then(indexed().zip_with[subtract](indexed[1]()).sum())
    var chained = indexed().filter(p.copy()).then(inner^)
    assert_equal(chained.run(xs, ys), Int32(4))
    assert_equal(chained.run(x, asarray(Span(ys), ctx)), Int32(4))
    assert_equal(both.run(x, asarray(Span(ys), ctx)).value(), Int32(4))
    assert_equal(both.run(xs, ys).value(), Int32(4))
    var (keys, lengths) = indexed().filter(p.copy()).then(indexed().run_lengths()).run(x)
    assert_equal(keys.to_host(), [Int32(3), 2])
    assert_equal(lengths.to_host(), [Int64(2), 1])
    var expanded = indexed().filter(p.copy()).then(indexed().flat_map[length, emit]()).run(x)
    assert_equal(expanded.to_host(), [Int64(30), 31, 32, 30, 31, 32, 20, 21])
    if ctx.api() != "metal" or Int(optimization_level) >= 3:
        var g = indexed().filter(p.copy()).then(indexed().group_by[summary](stage[digit]()))
        var (ids, (sums, first)) = g.run(x)
        assert_equal(ids.to_host(), [Int32(0)])
        assert_equal(sums.to_host(), [Int32(8)])
        assert_equal(first.to_host(), [Int32(3)])
        var job = indexed().filter(p.copy()).then(indexed().scan[advance](1))
        var seeds: List[Int32] = [10]
        var (_, expected) = job.run(seeds, xs)
        assert_equal(expected, [Int32(10), 13, 16])
        var (state, values) = job.run(asarray(Span(seeds), ctx), x)
        assert_equal(values.to_host(), [Int32(10), 13, 16])
        assert_equal(state.to_host(), [Int32(18)])
        var pair = (Static[.int32, 1]([1], ctx), Static[.int64, 1]([10], ctx))
        var scan = indexed().filter(p.copy()).then(indexed().scan[advance_pair, True](1))
        var (final, trace) = scan.run(pair, x)
        expect_values(final[0].to_host(), [Int32(9)])
        expect_values(final[1].to_host(), [Int64(28)])
        expect_values(trace[1].to_host(), [Int32(9), 6, 3])
        var none = indexed().filter(Above(Int32.max)).then(indexed().scan[advance_pair](1))
        var (unchanged, zero) = none.run(pair, x)
        expect_values(unchanged[1].to_host(), [Int64(10)])
        assert_equal(zero[0].size() + zero[1].size(), 0)


def paired(var x: Int32, var i: Int) -> Tuple[Int32, Int64]:
    return (x, Int64(i))


def products(ctx: DeviceContext.Unknown) raises:
    from sequence_jobs import fields
    from selection import expect_values
    var x = Static[.int32, 3]([0, 2, 1], ctx)
    var job = indexed().flat_map[length, paired]()
    var (items, positions) = job.run(x)
    expect_values(items.to_host(), [Int32(2), 2, 1])
    expect_values(positions.to_host(), [Int64(0), 1, 0])
    var (a, b) = job.run(empty_dyn[.int32, 1](0, ctx=ctx))
    assert_equal(a.size() + b.size(), 0)
    var out = (items^, positions^)
    var projection = indexed().map[fields]()
    projection.run_into(out, x)
    expect_values(out[0].to_host(), x.to_host())
    expect_values(out[1].to_host(), [Int64(0), 2, 1])
    var bad = (Static[.int32, 3]([8, 8, 8], ctx), Static[.int64, 2](ctx))
    var refused = False
    try:
        projection.run_into(bad, x)
    except:
        refused = True
    assert_true(refused)
    assert_equal(bad[0].to_host(), [Int32(8), 8, 8])
    from numax.core import TensorView
    from fp.functions import merge
    from fp.arrays import add
    var base = Static[.int32, 3]([7, 7, 7], ctx)
    var same = (TensorView(base.tile(), ctx), TensorView(base.tile(), ctx))
    refused = False
    try:
        indexed().map(merge(add(Int32(1)), add(Int32(2)))).run_into(same, x)
    except e:
        refused = "disjoint" in String(e)
    assert_true(refused)
    assert_equal(base.to_host(), [Int32(7), 7, 7])


struct Witness(ParallelMonoid):
    comptime Algebra = ProductMonoid[First, ProductMonoid[Add.Algebra, Add.Algebra]]


def three() -> type_of(first() & (total() & adjusted())):
    return first() & (total() & adjusted())


def parallel(ctx: DeviceContext.Unknown) raises:
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        return
    var xs = List[Int32](length=1031, fill=Int32(1))
    xs[0] = 0
    xs[1] = 2
    var job = indexed().fold_rows[three, parallel=Witness](1)
    var x = asarray(Span(xs), ctx)
    var (a, (b, c)) = job.run(x)
    assert_equal(a.to_host(), [Int32(2)])
    assert_equal(b.to_host(), [Int32(1031)])
    var ref_result = job.run(xs)
    assert_equal(c.to_host(), [ref_result[0][1][1]])
    var empty = empty_dyn[.int32, 2](2, 0, ctx=ctx)
    var (d, (_, f)) = indexed().fold_rows[three, parallel=Witness]().run(empty)
    assert_equal(d.to_host(), [Int32(0), 0])
    assert_equal(f.to_host(), [Int64(1), 1])


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        selected(Static[.int32, 1](gpu).context())
    else:
        selected(Static[.int32, 1]().context())
