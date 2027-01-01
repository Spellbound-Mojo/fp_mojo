"""Check logical coordinates and consumers with native host and device inputs."""

from max.gpu.host import DeviceContext
from numax.core.tensor import Static, asarray, empty_dyn
from fp.arrays import Plan, stage, add, Above
from fp.arrays._plan import _WithIndex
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
    var after = Plan(_WithIndex(indexed().slice(1, 5, 2)._take(), stage[label]()))
    var expected: List[Int32] = [7, 19]
    assert_equal(after.run(xs), expected)
    assert_equal(after.run(Span(xs)), expected)
    assert_equal(after.run(x).to_host(), expected)
    var before = Plan(_WithIndex(indexed()._take(), stage[label]())).slice(1, 5, 2)
    assert_equal(before.run(x).to_host(), [Int32(17), 39])
    var ys: List[Int32] = [3, 1]
    var y = asarray(Span(ys), ctx)
    var zip = indexed().zip_with[subtract](indexed[1]())
    var both = Plan(_WithIndex(zip^._take(), stage[label]())).map(add(Int32(2)))
    assert_equal(both.run(xs, ys), [Int32(5), 18])
    assert_equal(both.run(x, y).to_host(), [Int32(5), 18])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_equal(both.run(x, empty).size(), 0)
    var matrix = Static[.int32, 2, 2]([1, 2, 3, 4], ctx)
    var tagged = Plan(_WithIndex(indexed()._take(), stage[label]()))
    assert_equal(tagged.run(matrix).to_host(), [Int32(1), 12, 23, 34])


def widen(var x: Int32) -> Int64:
    return Int64(x) * 2


def columns[store: Bool](ctx: DeviceContext.Unknown) raises:
    from fp.numax._targets import _shaped, _Targets
    from fp.functions import merge
    var matrix = Static[.int32, 2, 2]([1, 2, 3, 4], ctx)
    var job = indexed().map(add(Int32(2))).fork[store](stage[widen](), add(Int32(-1)))
    comptime Targets = _Targets[type_of(job)._Parent, type_of(matrix)]
    var pair = job._natural[Targets]()
    var (a, b) = _shaped(job._producer(), pair, matrix)
    assert_equal(a.to_host(), [Int64(6), 8, 10, 12])
    assert_equal(b.to_host(), [Int32(2), 3, 4, 5])
    assert_equal(a.dim_at(0), 2)
    assert_equal(b.dim_at(1), 2)
    assert_true(a.context() == ctx and b.context() == ctx)
    var empty = empty_dyn[.int32, 2](0, 3, ctx=ctx)
    var (c, d) = _shaped(job._producer(), pair, empty)
    assert_equal(c.dim_at(1), 3)
    assert_equal(d.dim_at(0), 0)
    var mapped = indexed().map(merge(stage[widen](), add(Int32(-1))))
    var write = mapped._natural[_Targets[type_of(mapped)._Parent, type_of(matrix)]]()
    var (wide, narrow) = _shaped(mapped._producer(), write, matrix)
    from selection import expect_values
    var left: List[Int64] = [2, 4, 6, 8]
    var right: List[Int32] = [0, 1, 2, 3]
    expect_values(wide.to_host(), left)
    expect_values(narrow.to_host(), right)


def truth(ctx: DeviceContext.Unknown) raises:
    from fp.arrays._terminals import _indicator, _Logical
    var x = Static[.int32, 2, 3]([2, 0, -1, 5, 3, 0], ctx)
    var flags = indexed().map(_indicator(Above(Int32(0))))
    var by_row = flags^.combine_all[_Logical[True]](axis=1)
    var by_col = indexed().map(_indicator(Above(Int32(0)))).combine_all[_Logical[False]](axis=0)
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
    var forward = indexed().filter(Above(Int32(0))).map[ratio]()._items().scan[advance](2)
    var reverse = indexed().filter_map[positive]().map[ratio]()._items().scan[advance, True]()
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
    from numax.core import FloatLike

    def unchanged[T: FloatLike](x: T) -> T:
        return x.copy()

    var input = Static[.int32, 5]([0, 3, -2, 6, 0], ctx)
    var select = indexed().filter_map[positive_ratio]()
    var accepted = select.run(input)
    assert_true(accepted.context() == ctx)
    assert_equal(accepted.to_host(), [Float32(4), 2])
    var misses = Static[.int32, 2]([0, -3], ctx)
    var empty = select.run(misses)
    var total = indexed().map[unchanged]().sum()
    assert_equal(total.run(empty), Float32(0))
    assert_equal(indexed().product().run(empty), Float32(1))
    var refused = False
    try:
        _ = indexed().mean().run(empty)
    except e:
        refused = "nonempty slices" in String(e)
    assert_true(refused)
    if ctx.api() == "metal" and Int(optimization_level) < 2:
        return
    assert_equal(total.run(accepted), Float32(6))
    assert_equal(indexed().product().run(accepted), Float32(8))
    assert_equal(indexed().mean().run(accepted), Float32(3))
    assert_equal(indexed().minimum().run(accepted), Float32(2))
    assert_equal(indexed().maximum().run(accepted), Float32(4))


def check(ctx: DeviceContext.Unknown) raises:
    positions(ctx)
    truth(ctx)
    scans(ctx)
    statistics(ctx)
    columns[False](ctx)
    columns[True](ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
