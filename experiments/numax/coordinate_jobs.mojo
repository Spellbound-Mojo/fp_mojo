"""Exercise compositions as native jobs on the input context."""

from max.gpu.host import DeviceContext
from numax.core.tensor import Static, empty_dyn
from ordered import Add, Ordered
from selection import HostOnly, expect_values
from fp.arrays import Above, add, stage
from fp.iteration import sum
from fp.numax import indexed
from std.sys.compile import optimization_level
from std.testing import assert_equal, assert_true


def subtract(var x: Float32, var y: Float32) -> Float32:
    return x - y


def square(var x: Float32) -> Float32:
    return x * x


def shift(var x: Int32, var y: Int32) -> Int32:
    return x - y


def total() -> type_of(sum[.int32, 1]()):
    return sum[.int32, 1]()


def adjust(var x: Int32) -> Int64:
    return Int64(x) + 1


def squared(x: Int32) -> Int32:
    return x * x


def even(x: Int32) -> Bool:
    return x % 2 == 0


def adjusted() -> type_of(total().contramap(squared).filter(even).map(stage[adjust]())):
    return total().contramap(squared).filter(even).map(stage[adjust]())


def summaries(ctx: DeviceContext.Unknown) raises:
    from numax.core.tensor import asarray
    var xs = List[Int32](length=2054, fill=2)
    xs[31] = 3
    xs[32] = 4
    var x = asarray(Span(xs), ctx)
    var job = indexed().fold_rows[adjusted, parallel=Add](2)
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        var failed = False
        try:
            _ = job.run(x)
        except e:
            failed = "-O3" in String(e)
        assert_true(failed)
        return
    assert_equal(job.run(x).to_host(), job.run(xs))
    var short = Static[.int32, 7]([0, 1, 2, 3, 4, 5, 6], ctx)
    var out = empty_dyn[.int64, 1](1, ctx=ctx)
    indexed().fold_rows[adjusted, parallel=Add](1).run_into(out, short)
    assert_equal(out.to_host(), [Int64(57)])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_equal(job.run(empty).to_host(), [Int64(1), 1])


def advance(var carry: Int32, var x: Int32) -> Tuple[Int32, Int32]:
    return (carry + x, carry)


def centered() -> type_of(indexed().zip_with[shift](indexed[1]().map(add(Int32(1))).broadcast(axis=1))):
    return indexed().zip_with[shift](indexed[1]().map(add(Int32(1))).broadcast(axis=1))


def coordinates(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 2, 3]([1, 2, 3, 4, 6, 8], ctx)
    var offsets = Static[.int32, 2]([1, 5], ctx)
    var (sums, values) = centered().prefix[Add]().run(x, offsets)
    assert_equal(sums.to_host(), [Int32(0), 0])
    assert_equal(values.to_host(), [Int32(-1), -1, 0, -2, -2, 0])
    var extra = centered().zip_with[shift](indexed[2]())
    assert_equal(extra.run(x, offsets, x).to_host(), [Int32(-2), -2, -2, -6, -6, -6])
    var level = Int(optimization_level) if ctx.api() == "metal" else 3
    if level >= 2:
        var w = Static[.float32, 2, 3]([1, 2, 3, 4, 6, 8], ctx)
        var means = indexed().mean(axis=1).run(w)
        var deltas = indexed().zip_with[subtract](indexed[1]().broadcast(axis=1))
        var squares = deltas^.map[square]().sum(axis=1).run(w, means)
        assert_equal(squares.to_host(), [Float32(2), 8])
    if level >= 3:
        var parallel = indexed().filter(Above(Int32(2))).fold_rows[adjusted, parallel=Add]()
        assert_equal(parallel.run(x).to_host(), [Int64(1), 117])
        var selected = centered().filter(Above(Int32(0))).fold_rows[total]()
        assert_equal(selected.run(x, offsets).to_host(), [Int32(1), 2])
        var (last, before) = centered().scan[advance]().run(offsets, x, offsets)
        assert_equal(last.to_host(), offsets.to_host())
        assert_equal(before.to_host(), [Int32(1), 0, 0, 5, 3, 3])


def positive(var x: Int32) -> Optional[Int32]:
    return Optional(x) if x > 0 else None


def ratio(var x: Int32) -> Int32:
    return 60 // x


def sparse(ctx: DeviceContext.Unknown) raises:
    from fp.functions import flow
    var x = Static[.int32, 6]([0, 3, 5, 6, 0, -1], ctx)
    var mapped = indexed().filter_map[positive]().map(flow(stage[ratio](), add(Int32(1))))
    var selected = mapped^.filter(Above(Int32(12))).map(add(Int32(1)))
    assert_equal(selected.run(x).to_host(), [Int32(22), 14])
    if ctx.api() != "metal" or Int(optimization_level) >= 1:
        assert_equal(indexed().filter_map[positive]().map[ratio]().filter(Above(Int32(10))).count().run(x), 2)
    assert_equal(selected^.sum().run(x), Int32(36))
    var optional = indexed().filter_map[positive]().map[ratio]().filter(Above(Int32(10)))
    var (totals, values) = optional^.prefix[Add](2).run(x)
    assert_equal(totals.to_host(), [Int32(32), 0])
    assert_equal(values.to_host(), [Int32(0), 20, 32, 0, 0, 0])


def above_zero(var x: Int32) -> Bool:
    return x > 0


def truth(ctx: DeviceContext.Unknown) raises:
    var some = indexed().any[above_zero]()
    var every = indexed().all[above_zero]()
    var x = Static[.int32, 3]([2, 0, 3], ctx)
    var above = indexed().any(Above(Int32(0)))
    var all_above = indexed().all(Above(Int32(0)))
    assert_true(above.run(x))
    assert_true(not all_above.run(x))
    assert_true(not indexed().any(Above(Int32.max)).run(x))
    assert_true(some.run(x))
    assert_true(not every.run(x))
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_true(not some.run(empty))
    assert_true(every.run(empty))
    assert_true(not above.run(empty))
    assert_true(all_above.run(empty))
    var positive_values = Static[.int32, 2]([2, 3], ctx)
    assert_true(every.run(positive_values))
    assert_true(not indexed().drop(1).take(1).any[above_zero]().run(x))


def axes(ctx: DeviceContext.Unknown) raises:
    var empty = empty_dyn[.int32, 2](2, 0, ctx=ctx)
    var counts = indexed().filter(Above(Int32(0))).map[ratio]().count(axis=1)
    assert_equal(counts.run(empty).to_host(), [Int32(0), 0])
    if ctx.api() == "metal" and Int(optimization_level) < 1:
        return
    var x = Static[.int32, 2, 3]([0, 3, 5, 6, 0, -1], ctx)
    assert_equal(counts.run(x).to_host(), [Int32(2), 1])
    # A count needs ratio for the second predicate. The final host-only
    # stage would index an empty list if it were either submitted or run.
    var chain = indexed().filter_map[positive]().map[ratio]().filter(Above(Int32(10)))
    var present = chain^.map(HostOnly(List[Int32]())).count(axis=0)
    assert_equal(present.run(x).to_host(), [Int32(0), 1, 1])
    var columns = indexed().filter_map[positive]().map[ratio]().sum(axis=0)
    assert_equal(columns.run(x).to_host(), [Int32(10), 20, 12])
    var offsets = Static[.int32, 2]([1, 5], ctx)
    var hits = centered().filter(Above(Int32(0))).count(axis=0)
    assert_equal(hits.run(x, offsets).to_host(), [Int32(0), 1, 1])


def ordered(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 2, 3]([0, 3, 5, 6, 2, -1], ctx)
    var rows = indexed().combine_all[Ordered](axis=1)
    var cols = indexed().combine_all[Ordered](axis=0)
    assert_equal(rows.run(x).to_host(), [Int32(3), 6])
    assert_equal(cols.run(x).to_host(), [Int32(6), 3, 5])
    var sparse = indexed().filter(Above(Int32(3))).combine_all[Ordered](axis=0)
    assert_equal(sparse.run(x).to_host(), [Int32(6), 0, 5])
    var empty = empty_dyn[.int32, 2](0, 3, ctx=ctx)
    assert_equal(cols.run(empty).to_host(), [Int32(0), 0, 0])
    assert_equal(rows.run(empty).size(), 0)


def widen(var x: Int32) -> Int64:
    return Int64(x)


def products(ctx: DeviceContext.Unknown) raises:
    from fp.functions import merge
    var job = indexed().map(merge(add(Int32(1)), stage[widen]()))
    var x = Static[.int32, 3]([0, -1, 3], ctx)
    var (a, b) = job.run(x)
    var left: List[Int32] = [1, 0, 4]
    var right: List[Int64] = [0, -1, 3]
    expect_values(a.to_host(), left)
    expect_values(b.to_host(), right)
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    var (c, d) = job.run(empty)
    assert_equal(c.size() + d.size(), 0)


def moments(ctx: DeviceContext.Unknown) raises:
    from numax.core import FloatLike

    def twice[T: FloatLike](x: T) -> T:
        return x + x

    var rows = indexed().mean_variance(axis=1)
    var none = empty_dyn[.float32, 2](0, 2, ctx=ctx)
    var (a, b) = rows.run(none)
    assert_equal(a.size() + b.size(), 0)
    var empty = empty_dyn[.float32, 2](2, 0, ctx=ctx)
    var rejected = False
    try:
        _ = rows.run(empty)
    except e:
        rejected = "ddof" in String(e)
    assert_true(rejected)
    var x = Static[.float32, 2, 2]([1, 2, 4, 6], ctx)
    for k in [-1, 2]:
        rejected = False
        try:
            _ = indexed().mean_variance(axis=0, ddof=k).run(x)
        except e:
            rejected = "ddof" in String(e)
        assert_true(rejected)
    if ctx.api() == "metal" and Int(optimization_level) < 2:
        rejected = False
        try:
            _ = rows.run(x)
        except e:
            rejected = "statistics on Metal" in String(e)
        assert_true(rejected)
        return
    var (means, variances) = rows.run(x)
    assert_true(means.context() == ctx and variances.context() == ctx)
    assert_equal(means.to_host(), [Float32(1.5), 5])
    assert_equal(variances.to_host(), [Float32(0.25), 1])
    var cols = indexed().map[twice]().mean_variance(axis=0, ddof=1)
    var (doubled, sample) = cols.run(x)
    assert_equal(doubled.to_host(), [Float32(5), 8])
    assert_equal(sample.to_host(), [Float32(18), 32])


def check(ctx: DeviceContext.Unknown) raises:
    summaries(ctx)
    coordinates(ctx)
    sparse(ctx)
    truth(ctx)
    axes(ctx)
    ordered(ctx)
    products(ctx)
    moments(ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
