"""Check resident operands, matrix rows and local products on each device."""

from max.gpu.host import DeviceContext
from numax.core import FloatLike
from numax.core.tensor import Static, empty_dyn, asarray
from fp.algebra import SIMDSumMonoid
from fp.arrays import ParallelMonoid, Above, add, stage
from fp.iteration import sum, partition, count
from fp.numax import indexed
from std.sys.compile import optimization_level
from std.testing import assert_equal, assert_true


def twice[T: FloatLike](x: T) -> T:
    return x + x


def difference[T: FloatLike](x: T, y: T) -> T:
    return x - y


def integer(var x: Float32) -> Int32:
    return Int32(x)


def numerical(ctx: DeviceContext.Unknown) raises:
    var x = Static[.float32, 2, 3]([1, 2, 3, 4, 5, 6], ctx).as_dynamic()
    var y = Static[.float32, 2, 3]([1, 3, 5, 1, 3, 5], ctx)
    var z = empty_dyn[.float32, 2](2, 3, ctx=ctx)
    var f = indexed().map[twice]()
    var pairs = f.zip_with[difference](indexed[1]())
    var expected: List[Float32] = [1, 1, 1, 7, 7, 7]
    var allocated = pairs.run(left=x, right=y)
    assert_equal(allocated.dim_at(0), 2)
    assert_equal(allocated.dim_at(1), 3)
    assert_equal(allocated.to_host(), expected)
    pairs.run_into(z, x, y)
    assert_equal(z.to_host(), expected)
    f.run_into(z, x)
    assert_equal(z.to_host(), [Float32(2), 4, 6, 8, 10, 12])
    var bound = f.map[difference](Float32(2))
    bound.run_into(z, x)
    assert_equal(z.to_host(), [Float32(0), 2, 4, 6, 8, 10])
    assert_equal(bound.run(x).to_host(), z.to_host())
    var converted = f.copy().map[integer]()
    assert_equal(converted.run(x).to_host(), [Int32(2), 4, 6, 8, 10, 12])
    var typed = pairs.copy().map(stage[integer]())
    assert_equal(typed.run(x, y).to_host(), [Int32(1), 1, 1, 7, 7, 7])
    var swapped = empty_dyn[.float32, 2](3, 2, ctx=ctx)
    var rejected = False
    try:
        pairs.run_into(z, x, swapped)
    except e:
        rejected = "shape" in String(e)
    assert_true(rejected)
    assert_equal(z.to_host(), [Float32(0), 2, 4, 6, 8, 10])
    var empty = empty_dyn[.float32, 2](3, 0, ctx=ctx)
    assert_equal(pairs.run(empty, empty).size(), 0)


def shift(var x: Int32, var y: Int32) -> Int32:
    return x - y


def singleton(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [2, 4, 5]
    var scale: List[Int32] = [11]
    var x = asarray(Span(xs), ctx)
    var total = Static[.int32, 1](ctx)
    indexed().sum().run_into(total, x)
    var job = indexed().zip_with[shift](indexed[1]().broadcast())
    var expected: List[Int32] = [-9, -7, -6]
    assert_equal(job.run(xs, scale), expected)
    assert_equal(job.run(Span(xs), Span(scale)), expected)
    assert_equal(job.run(x, total).to_host(), expected)
    var target = empty_dyn[.int32, 1](len(xs), ctx=ctx)
    job.run_into(target, x, total)
    assert_equal(target.to_host(), expected)
    var empty = asarray(Span(xs)[:0], ctx)
    assert_equal(job.run(empty, total).size(), 0)
    var rejected = False
    try:
        _ = job.run(empty, x)
    except e:
        rejected = "exactly one" in String(e)
    assert_true(rejected)
    assert_equal(indexed().zip_with[shift](indexed[1]()).run(x, total).size(), 1)
    assert_equal(job^.sum().run(x, total), Int32(-22))


def statistics(ctx: DeviceContext.Unknown) raises:
    from std.utils.numerics import inf
    var x = Static[.float32, 2, 3]([1, 2, 3, 4, 5, 6], ctx).as_dynamic()
    var y = Static[.float32, 3]([2, -3, 5], ctx)
    var empty = empty_dyn[.float32, 2](2, 0, ctx=ctx)
    assert_equal(indexed().product(axis=1).run(empty).to_host(), [Float32(1), 1])
    assert_equal(indexed().maximum(axis=0).run(empty).size(), 0)
    var rejected = False
    try:
        _ = indexed().minimum(axis=1).run(empty)
    except e:
        rejected = "nonempty" in String(e)
    assert_true(rejected)
    var none = empty_dyn[.float32, 1](0, ctx=ctx)
    assert_equal(indexed().product().run(none), Float32(1))
    assert_equal(indexed().take(0).product().run(y), Float32(1))
    rejected = False
    try:
        _ = indexed().mean().run(none)
    except e:
        rejected = "nonempty" in String(e)
    assert_true(rejected)
    if ctx.api() == "metal" and Int(optimization_level) < 2:
        rejected = False
        try:
            _ = indexed().mean(axis=1).run(x)
        except e:
            rejected = "-O2" in String(e)
        assert_true(rejected)
        rejected = False
        try:
            _ = indexed[1]().maximum().run(none, y)
        except e:
            rejected = "-O2" in String(e)
        assert_true(rejected)
        return
    assert_equal(indexed[1]().maximum().run(none, y), Float32(5))
    assert_equal(indexed().minimum().run(y), Float32(-3))
    assert_equal(indexed().maximum().run(y), Float32(5))
    assert_equal(indexed().product().run(y), Float32(-30))
    assert_equal(indexed().minimum(axis=0).run(x).to_host(), [Float32(1), 2, 3])
    assert_equal(indexed().maximum(axis=1).run(x).to_host(), [Float32(3), 6])
    assert_equal(indexed().product(axis=1).run(x).to_host(), [Float32(6), 120])
    assert_equal(indexed().mean(axis=1).run(x).to_host(), [Float32(2), 5])
    var series = Static[.float32, 4]([1, 3, 5, 7], ctx)
    assert_equal(indexed().mean().run(series), Float32(4))
    var spread = indexed().map[twice]()
    assert_equal(spread.mean().run(series), Float32(8))
    assert_equal(spread.mean(axis=0).run(x).to_host(), [Float32(5), 7, 9])
    assert_equal(spread.minimum().run(y), Float32(-6))
    assert_equal(spread.maximum(axis=0).run(x).to_host(), [Float32(8), 10, 12])
    var stored = Static[.float32, 1](ctx)
    spread.product().run_into(stored, y)
    assert_equal(stored.to_host(), [Float32(-240)])
    spread.product().run_into(stored, none)
    assert_equal(stored.to_host(), [Float32(1)])
    var products = spread.zip_with[difference](indexed[1]())
    assert_equal(products.product().run(y, y), Float32(-30))
    var i = inf[.float32]()
    var edges = Static[.float32, 2, 2]([i, i, -i, -i], ctx)
    assert_equal(indexed().minimum(axis=1).run(edges).to_host(), [i, -i])
    assert_equal(indexed().maximum(axis=1).run(edges).to_host(), [i, -i])


def normalize(var x: Float32, var total: Float32) -> Float32:
    return x / total


def coordinate_zip(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 2, 3]([1, 2, 3, 4, 5, 6], ctx).as_dynamic()
    var y = Static[.int32, 2]([1, 4], ctx)
    var z = Static[.int32, 3]([1, 2, 3], ctx)
    var rows = indexed().zip_with[shift](indexed[1]().broadcast(axis=1))
    var cols = indexed().zip_with(indexed[1]().broadcast(axis=0), stage[shift]()).map[widen]()
    var result = rows.run(x, y)
    var expected: List[Int32] = [0, 1, 2, 0, 1, 2]
    assert_equal(result.to_host(), expected)
    assert_equal(cols.run(x, z).to_host(), [Int64(0), 0, 0, 6, 6, 6])
    var rejected = False
    try:
        rows.run_into(result, x, z)
    except e:
        rejected = "retained" in String(e)
    assert_true(rejected)
    assert_equal(result.to_host(), expected)
    var empty = empty_dyn[.int32, 2](2, 0, ctx=ctx)
    assert_equal(rows.run(empty, y).size(), 0)
    rejected = False
    try:
        _ = indexed().zip_with[shift](indexed[1]().broadcast(axis=2)).run(x, y)
    except e:
        rejected = "axis" in String(e)
    assert_true(rejected)


def axes(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 2, 3]([1, 2, 3, 4, 5, 6], ctx)
    var bad = False
    try:
        _ = indexed().sum(axis=2).run(x)
    except e:
        bad = "axis" in String(e)
    assert_true(bad)
    var empty = empty_dyn[.float32, 2](3, 0, ctx=ctx)
    assert_equal(indexed().sum(axis=0).run(empty).size(), 0)
    assert_equal(indexed().sum(axis=1).run(empty).to_host(), [Float32(0), 0, 0])
    if ctx.api() == "metal" and Int(optimization_level) < 1:
        bad = False
        try:
            _ = indexed().sum(axis=1).run(x)
        except e:
            bad = "-O1" in String(e)
        assert_true(bad)
        return
    assert_equal(indexed().sum(axis=1).run(x).to_host(), [Int32(6), 15])
    assert_equal(indexed().sum(axis=0).run(x).to_host(), [Int32(5), 7, 9])
    var y = Static[.float32, 2, 3]([1, 2, 3, 4, 5, 6], ctx).as_dynamic()
    assert_equal(indexed().sum(axis=0).run(y).to_host(), [Float32(5), 7, 9])
    assert_equal(indexed().sum(axis=1).run(y).to_host(), [Float32(6), 15])
    var values = Static[.float32, 2, 2]([1, 3, 4, 4], ctx)
    var sums = indexed().sum(axis=1).run(values)
    var fractions = indexed().zip_with[normalize](indexed[1]().broadcast(axis=1))
    assert_equal(fractions.run(values, sums).to_host(), [Float32(0.25), 0.75, 0.5, 0.5])
    var score = indexed().map[twice]()
    assert_equal(score.sum(axis=1).run(y).to_host(), [Float32(12), 30])
    var paired_scores = score.zip_with[difference](indexed[1]())
    var expected = paired_scores.specialize[Float32]().sum(axis=0).run(y, y)
    assert_equal(paired_scores.sum(axis=0).run(y, y).to_host(), expected.to_host())
    var diff = indexed().zip_with[shift](indexed[1]())
    assert_equal(diff^.sum(axis=1).run(x, x).to_host(), [Int32(0), 0])


def total() -> type_of(sum[.int32, 1]().take(2)):
    return sum[.int32, 1]().take(2)


def summary() -> type_of(sum[.int32, 1]() & count[Int32]()):
    return sum[.int32, 1]() & count[Int32]()


def paired() -> type_of(total() & sum[.int32, 1]().map(stage[widen]())):
    return total() & sum[.int32, 1]().map(stage[widen]())


def even(x: Int32) -> Bool:
    return x % 2 == 0


def split() -> type_of(partition(even, paired(), total()).take(3)):
    return partition(even, paired(), total()).take(3)


def first_two() -> type_of(sum[.int64, 1]().take(2)):
    return sum[.int64, 1]().take(2)


def divide(var x: Int32) -> Int64:
    return 120 // Int64(x)


def advance(var carry: Int32, var x: Int32) -> Tuple[Int32, Float32]:
    return (carry + x, Float32(carry))


struct Add(ParallelMonoid):
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def rows(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 2, 3]([1, 2, 3, 4, 5, 6], ctx).as_dynamic()
    var prefix = indexed().prefix[Add, True, True]()
    var (totals, values) = prefix.run(x)
    assert_equal(totals.to_host(), [Int32(6), 15])
    assert_equal(values.dim_at(1), 3)
    assert_equal(values.to_host(), [Int32(5), 3, 0, 11, 6, 0])
    var positives = indexed().filter(Above(Int32(3))).prefix[Add, True, True]()
    var (sums, retained) = positives.run(x)
    assert_equal(sums.to_host(), [Int32(0), 15])
    assert_equal(retained.to_host(), [Int32(0), 0, 0, 11, 6, 0])
    var scan = indexed().scan[advance, True]()
    var seeds = Static[.int32, 2]([10, 20], ctx)
    var empty = empty_dyn[.int32, 2](2, 0, ctx=ctx)
    var (kept, none) = scan.run(seeds, empty)
    assert_equal(kept.to_host(), seeds.to_host())
    assert_equal(none.dim_at(0), 2)
    assert_equal(none.dim_at(1), 0)
    var no_rows = empty_dyn[.int32, 2](0, 3, ctx=ctx)
    var (no_totals, matrix) = prefix.run(no_rows)
    assert_equal(no_totals.size(), 0)
    assert_equal(matrix.dim_at(0), 0)
    assert_equal(matrix.dim_at(1), 3)
    var missing = empty_dyn[.int32, 1](1, ctx=ctx)
    var mismatch = False
    try:
        _ = scan.run(missing, x)
    except e:
        mismatch = "one seed" in String(e)
    assert_true(mismatch)
    var fold = indexed().fold_rows[total]()
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        var rejected = False
        try:
            _ = fold.run(x)
        except e:
            rejected = "-O3" in String(e)
        assert_true(rejected)
        rejected = False
        try:
            _ = scan.run(seeds, x)
        except e:
            rejected = "-O3" in String(e)
        assert_true(rejected)
        return
    var pair = indexed().fold_rows[paired]()
    var (early, complete) = pair.run(x)
    assert_equal(early.to_host(), [Int32(3), 9])
    assert_equal(complete.to_host(), [Int64(12), 30])
    assert_true(early.context() == ctx and complete.context() == ctx)
    var (a, b) = pair.run(empty)
    assert_equal(a.to_host(), [Int32(0), 0])
    assert_equal(b.to_host(), [Int64(0), 0])
    var cells = Static[.int32, 3, 4]([0, 3, 0, 4, 0, -3, 0, 0, 2, 5, 6, 8], ctx)
    var ((even_first, even_all), odd) = indexed().fold_rows[split]().run(x)
    assert_equal(even_first.to_host(), [Int32(2), 10])
    assert_equal(even_all.to_host(), [Int64(4), 20])
    assert_equal(odd.to_host(), [Int32(4), 5])
    var flat = indexed().fold_rows[split](2)
    var local = x.to_host()
    var expected_split = flat.run(local)
    var ((ea, eb), o) = flat.run(asarray(Span(local), ctx))
    assert_equal(ea.to_host()[0], expected_split[0][0][0])
    assert_equal(eb.to_host()[1], expected_split[1][0][1])
    assert_equal(o.to_host()[0], expected_split[0][1])
    var summarize = indexed().filter(Above(Int32(0))).fold_rows[summary]()
    var (amount, hits) = summarize.run(cells)
    assert_equal(amount.to_host(), [Int32(7), 0, 21])
    assert_equal(hits.to_host(), [Int(2), 0, 4])
    var guarded = indexed().filter(Above(Int32(0))).map[divide]().fold_rows[first_two]()
    var expected: List[Int64] = [70, 0, 84]
    assert_equal(guarded.run(cells).to_host(), expected)
    assert_equal(guarded.run(empty).to_host(), [Int64(0), 0])
    var sparse = indexed().filter_map[reciprocal]().fold_rows[first_two]()
    assert_equal(sparse.run(cells).to_host(), expected)
    var flat_guard = indexed().filter_map[reciprocal]().fold_rows[first_two](3)
    var xs = cells.to_host()
    assert_equal(flat_guard.run(xs), expected)
    assert_equal(flat_guard.run(asarray(Span(xs), ctx)).to_host(), expected)
    assert_equal(fold.run(x).to_host(), [Int32(3), 9])
    assert_equal(fold.run(no_rows).size(), 0)
    assert_equal(fold.run(empty).to_host(), [Int32(0), 0])
    var (final, out) = scan.run(seeds, x)
    assert_equal(final.to_host(), [Int32(16), 35])
    assert_equal(out.dim_at(0), 2)
    assert_equal(out.dim_at(1), 3)
    assert_equal(out.to_host(), [Float32(15), 13, 10, 31, 26, 20])


def widen(var x: Int32) -> Int64:
    return Int64(x) * 2


def forks[store: Bool](ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [1, 2, 3]
    var job = indexed().map(add(Int32(2))).fork[store](add(Int32(5)), stage[widen]())
    var (a, b) = job.run(xs)
    var x = asarray(Span(xs), ctx)
    var (left, right) = job.run(x)
    assert_equal(left.to_host(), a)
    assert_equal(right.to_host(), b)
    assert_true(left.context() == ctx and right.context() == ctx)
    var (l, r) = job.run(asarray(Span(xs)[:0], ctx))
    assert_equal(l.size(), 0)
    assert_equal(r.size(), 0)


def reciprocal(var x: Int32) -> Optional[Int64]:
    if x > 0:
        return Optional(divide(x))
    return None


def optional(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [0, 3, -1, 5, 10]
    var x = asarray(Span(xs), ctx)
    var job = indexed().filter_map[reciprocal]()
    var expected: List[Int64] = [40, 24, 12]
    assert_equal(job.run(xs), expected)
    assert_equal(job.run(x).to_host(), expected)
    assert_equal(job.run(asarray(Span(xs)[:1], ctx)).size(), 0)
    assert_equal(job.run(asarray(Span(xs)[3:], ctx)).to_host(), [Int64(24), 12])
    assert_equal(indexed().filter_map[reciprocal]().sum().run(x), Int64(76))
    if ctx.api() != "metal" or Int(optimization_level) >= 1:
        assert_equal(job^.count().run(x), 3)
    var less = indexed().filter_map(stage[reciprocal]()).filter(Above(Int64(15)))
    assert_equal(less^.map(add(Int64(1))).run(x).to_host(), [Int64(41), 25])


def check(ctx: DeviceContext.Unknown) raises:
    numerical(ctx)
    singleton(ctx)
    axes(ctx)
    coordinate_zip(ctx)
    statistics(ctx)
    rows(ctx)
    forks[False](ctx)
    forks[True](ctx)
    optional(ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
