"""Check logical coordinates and consumers with native host and device inputs."""

from max.gpu.host import DeviceContext
from numax.core.tensor import Static, asarray, empty_dyn
from fp.arrays import stage, add, Above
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
    var after = indexed().slice(1, 5, 2).map_with_index[label]()
    var expected: List[Int32] = [7, 19]
    assert_equal(after.run(xs), expected)
    assert_equal(after.run(Span(xs)), expected)
    assert_equal(after.run(x).to_host(), expected)
    var before = indexed().map_with_index(stage[label]()).slice(1, 5, 2)
    assert_equal(before.run(x).to_host(), [Int32(17), 39])
    var ys: List[Int32] = [3, 1]
    var y = asarray(Span(ys), ctx)
    var zip = indexed().zip_with[subtract](indexed[1]())
    var both = zip^.map_with_index[label]().map(add(Int32(2)))
    assert_equal(both.run(xs, ys), [Int32(5), 18])
    assert_equal(both.run(x, y).to_host(), [Int32(5), 18])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_equal(both.run(x, empty).size(), 0)
    var matrix = Static[.int32, 2, 2]([1, 2, 3, 4], ctx)
    var tagged = indexed().map_with_index(stage[label]())
    assert_equal(tagged.run(matrix).to_host(), [Int32(1), 12, 23, 34])
    # Number a view whose physical stride differs from its logical step.
    from layout import TileTensor
    from layout.layout import Layout
    from std.utils.coord import Coord
    from numax.core import TensorView
    var tile = x.tile()
    var every_other = TensorView(TileTensor(tile.unsafe_ptr(), Layout(Coord(3), Coord(2))), ctx)
    assert_equal(tagged.run(every_other).to_host(), [Int32(6), 18, 30])
    assert_equal(indexed().find(Above(Int32(6))).run(every_other), Optional(Int32(8)))


def widen(var x: Int32) -> Int64:
    return Int64(x) * 2


def columns[store: Bool](ctx: DeviceContext.Unknown) raises:
    from fp.functions import merge
    var matrix = Static[.int32, 2, 2]([1, 2, 3, 4], ctx)
    var job = indexed().map(add(Int32(2))).fork[store](stage[widen](), add(Int32(-1)))
    var (a, b) = job.run(matrix)
    assert_equal(a.to_host(), [Int64(6), 8, 10, 12])
    assert_equal(b.to_host(), [Int32(2), 3, 4, 5])
    assert_equal(a.dim_at(0), 2)
    assert_equal(b.dim_at(1), 2)
    assert_true(a.context() == ctx and b.context() == ctx)
    var empty = empty_dyn[.int32, 2](0, 3, ctx=ctx)
    var (c, d) = job.run(empty)
    assert_equal(c.dim_at(1), 3)
    assert_equal(d.dim_at(0), 0)
    var mapped = indexed().map(merge(stage[widen](), add(Int32(-1))))
    var (wide, narrow) = mapped.run(matrix)
    from selection import expect_values
    var left: List[Int64] = [2, 4, 6, 8]
    var right: List[Int32] = [0, 1, 2, 3]
    expect_values(wide.to_host(), left)
    expect_values(narrow.to_host(), right)


def truth(ctx: DeviceContext.Unknown) raises:
    def pos(var x: Int32) -> Bool:
        return x > 0

    var x = Static[.int32, 2, 3]([2, 0, -1, 5, 3, 0], ctx)
    var by_row = indexed().any(Above(Int32(0)), axis=1)
    var by_col = indexed().all[pos](axis=0)
    assert_equal(indexed().map(add(Int32(-3))).any[pos](axis=1).run(x).to_host(), [Int32(0), 1])
    assert_equal(indexed().all(Above(Int32(-2)), axis=1).run(x).to_host(), [Int32(1), 1])
    var yes = by_row.run(x)
    assert_true(yes.context() == ctx)
    assert_equal(yes.to_host(), [Int32(1), 1])
    assert_equal(by_col.run(x).to_host(), [Int32(1), 0, 0])
    var no_rows = empty_dyn[.int32, 2](0, 3, ctx=ctx)
    var no_cols = empty_dyn[.int32, 2](2, 0, ctx=ctx)
    assert_equal(by_col.run(no_rows).to_host(), [Int32(1), 1, 1])
    assert_equal(by_row.run(no_cols).to_host(), [Int32(0), 0])
    assert_equal(by_row.run(no_rows).size(), 0)
    assert_equal(by_col.run(no_cols).size(), 0)
    var invalid = False
    try:
        _ = indexed().any[pos](axis=2).run(no_cols)
    except e:
        invalid = "matrix axis" in String(e)
    assert_true(invalid)


def advance(var carry: Int32, var item: Optional[Int32]) -> Tuple[Int32, Int32]:
    if not item:
        return (carry, -1)
    var next = carry + item.take()
    return (next, next)


def scans(ctx: DeviceContext.Unknown) raises:
    from coordinate_jobs import ratio, positive
    var raw: List[Int32] = [0, 3, 5, 6, 0, -1]
    var seeds: List[Int32] = [1, 2]
    var matrix = Static[.int32, 2, 3](raw.copy(), ctx)
    var x = asarray(Span(raw), ctx)
    var initial = asarray(Span(seeds), ctx)
    var forward = indexed().filter(Above(Int32(0))).map[ratio]().scan[advance](2)
    var reverse = indexed().filter_map[positive]().map[ratio]().scan[advance, True]()
    var (totals, emitted) = forward.run(seeds, raw)
    assert_equal(totals, [Int32(33), 12])
    assert_equal(emitted, [Int32(-1), 21, 33, 12, -1, -1])
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        var refused = False
        try:
            _ = reverse.run(initial, matrix)
        except e:
            refused = "-O3" in String(e)
        assert_true(refused)
        return
    var (a, b) = forward.run(initial, x)
    assert_equal(a.to_host(), totals)
    assert_equal(b.to_host(), emitted)
    var (c, d) = reverse.run(initial, matrix)
    assert_equal(c.to_host(), totals)
    assert_equal(d.to_host(), [Int32(-1), 33, 13, 12, -1, -1])
    var empty = empty_dyn[.int32, 2](2, 0, ctx=ctx)
    var (e, f) = reverse.run(initial, empty)
    assert_equal(e.to_host(), seeds)
    assert_equal(f.size(), 0)


def positive_ratio(var x: Int32) -> Optional[Float32]:
    if x <= 0:
        return None
    return Optional(Float32(12) / Float32(x))


def statistics(ctx: DeviceContext.Unknown) raises:
    var input = Static[.int32, 5]([0, 3, -2, 6, 0], ctx)
    var select = indexed().filter_map[positive_ratio]()
    var accepted = select.run(input)
    assert_true(accepted.context() == ctx)
    assert_equal(accepted.to_host(), [Float32(4), 2])
    var misses = Static[.int32, 2]([0, -3], ctx)
    assert_equal(select.run(misses).size(), 0)
    var total = indexed().filter_map[positive_ratio]().sum()
    assert_equal(total.run(misses), Float32(0))
    assert_equal(total.run(empty_dyn[.int32, 1](0, ctx=ctx)), Float32(0))
    assert_equal(indexed().filter_map[positive_ratio]().product().run(misses), Float32(1))
    var refused = False
    try:
        _ = indexed().filter_map[positive_ratio]().mean().run(misses)
    except e:
        refused = "nonempty slices" in String(e)
    assert_true(refused)
    if ctx.api() == "metal" and Int(optimization_level) < 2:
        refused = False
        try:
            _ = total.run(input)
        except e:
            refused = "-O2" in String(e)
        assert_true(refused)
        return
    assert_equal(total.run(input), Float32(6))
    assert_equal(indexed().filter_map[positive_ratio]().product().run(input), Float32(8))
    assert_equal(indexed().filter_map[positive_ratio]().mean().run(input), Float32(3))
    assert_equal(indexed().filter_map[positive_ratio]().minimum().run(input), Float32(2))
    assert_equal(indexed().filter_map[positive_ratio]().maximum().run(input), Float32(4))


def searches(ctx: DeviceContext.Unknown) raises:
    from coordinate_jobs import positive
    var values: List[Int32] = [0, -1, 3, -5, 6]
    var x = asarray(Span(values), ctx)
    var find = indexed().find(Above(Int32(0)))
    var first = indexed().find_map[positive_ratio]()
    assert_equal(find.run(x), Optional(Int32(3)))
    assert_equal(indexed().find(Above(Int32(-1))).run(x), Optional(Int32(0)))
    assert_equal(find.run(x), find.run(Span(values)))
    assert_equal(first.run(x), Optional(Float32(4)))
    assert_equal(first.run(x), first.run(values))
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_true(not find.run(empty))
    assert_true(not first.run(empty))
    var none = Static[.int32, 2]([0, -3], ctx)
    assert_true(not find.run(none))
    var y = Static[.int32, 4]([5, 3, 0, 7], ctx)
    var take = indexed().take_while(Above(Int32(0)))
    var drop = indexed().drop_while(Above(Int32(0)))
    assert_equal(take.run(y).to_host(), [Int32(5), 3])
    assert_equal(drop.run(y).to_host(), [Int32(0), 7])
    assert_equal(take.run(x).size(), 0)
    assert_equal(drop.run(x).to_host(), values)
    assert_equal(drop.run(x).to_host(), drop.run(values))
    assert_equal(take.run(empty).size(), 0)
    var every = Static[.int32, 2]([5, 2], ctx)
    assert_equal(drop.run(every).size(), 0)
    assert_equal(take.run(every).to_host(), every.to_host())
    var big = List[Int32](length=1027, fill=0)
    big[1025] = 4
    big[1026] = 5
    assert_equal(find.run(asarray(Span(big), ctx)), Optional(Int32(4)))
    var last = indexed().slice(3, 5).find_map(stage[positive]())
    assert_equal(last.run(x), Optional(Int32(6)))


def optional_totals(ctx: DeviceContext.Unknown) raises:
    from ordered import Add
    var xs: List[Int32] = [1, -1]
    var x = asarray(Span(xs), ctx)
    var maybe = indexed().reduce_optional[Add]()
    assert_equal(maybe.run(x), Optional(Int32(0)))
    assert_equal(maybe.run(x), maybe.run(xs))
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_true(not maybe.run(empty))
    var none = indexed().drop(2).reduce_optional[Add]()
    assert_true(not none.run(x))
    assert_true(not none.run(Span(xs)))
    var invalid = indexed().slice(3, 3).reduce_optional[Add]()
    var rejected = False
    try:
        _ = invalid.run(x)
    except:
        rejected = True
    assert_true(rejected)
    var total = indexed().map(add(Int32(5))).reduce_optional[Add]()
    assert_equal(total.run(x), Optional(Int32(10)))


def check(ctx: DeviceContext.Unknown) raises:
    positions(ctx)
    truth(ctx)
    scans(ctx)
    statistics(ctx)
    searches(ctx)
    optional_totals(ctx)
    columns[False](ctx)
    columns[True](ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
