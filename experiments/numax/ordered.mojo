"""Compare ordered row jobs across host lists and native tensors."""

from max.gpu.host import DeviceContext
from numax.core.tensor import asarray, Static
from std.testing import assert_equal, assert_true
from std.sys.compile import optimization_level
from fp.algebra import IntSumMonoid, Monoid, ProductMonoid, SIMDSumMonoid
from fp.arrays import ParallelMonoid, add, stage
from fp.iteration import sum, count, combine_all
from fp.numax import indexed


struct First(Monoid):
    """Keep the first nonzero input. Regrouping is legal, permutation is observable."""
    comptime Value = Int32

    @staticmethod
    def empty() -> Int32:
        return 0

    @staticmethod
    def combine(var left: Int32, var right: Int32) -> Int32:
        return left if left != 0 else right


struct Ordered(ParallelMonoid):
    comptime Algebra = First


struct Add(ParallelMonoid):
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def prefixes[P: ParallelMonoid, reverse: Bool, exclusive: Bool](
    xs: List[Int32], ctx: DeviceContext.Unknown,
) raises:
    var x = asarray(Span(xs), ctx)
    var job = indexed().prefix[P, reverse, exclusive](2)
    var (sums, values) = job.run(x)
    var (expected, prefixes) = job.run(xs)
    assert_true(sums.context() == ctx and values.context() == ctx)
    assert_equal(sums.to_host(), rebind[List[Int32]](expected))
    assert_equal(values.to_host(), rebind[List[Int32]](prefixes))


def first() -> type_of(combine_all[First]()):
    return combine_all[First]()


def check(ctx: DeviceContext.Unknown) raises:
    scans(ctx)
    folds(ctx)
    for width in [0, 1, 31, 32, 33, 1027]:
        var xs = List[Int32](length=width * 2, fill=0)
        var total = Int32(0)
        for i in range(len(xs)):
            if i % 7 == 1 or i % 7 == 2:
                xs[i] = Int32(i + 1)
                total += xs[i]
        var x = asarray(Span(xs), ctx)
        if ctx.api() != "metal" or Int(optimization_level) >= 3:
            var parallel = indexed().fold_rows[first, parallel=Ordered](2)
            assert_equal(parallel.run(x).to_host(), parallel.run(xs))
        assert_equal(indexed().sum().run(x), total)
        # At width 1027 there are two further levels. Neither can
        # apply a captured map again to an intermediate group total.
        var shifted = indexed().map(add(Int32(3))).prefix[Add, True, True](2)
        var (totals, suffixes) = shifted.run(x)
        var (reference, expected) = shifted.run(xs)
        # Host and tensor jobs share the prefix step. Check it independently,
        # especially at group boundaries and for the short final group.
        for row in range(2):
            var suffix = Int32(0)
            for j in range(width):
                var at = (row + 1) * width - j - 1
                assert_equal(expected[at], suffix)
                suffix += xs[at] + 3
            assert_equal(reference[row], suffix)
        assert_equal(totals.to_host(), reference)
        assert_equal(suffixes.to_host(), expected)
        assert_equal(indexed().combine_all[Ordered]().run(x), Int32(2 if width else 0))
        if width:
            assert_equal(indexed().reduce[Ordered]().run(x), Int32(2))
        else:
            var failed = False
            try:
                _ = indexed().reduce[Ordered]().run(x)
            except e:
                failed = "nonempty" in String(e)
            assert_true(failed)
        prefixes[Ordered, False, False](xs, ctx)
        prefixes[Ordered, True, True](xs, ctx)
        prefixes[Add, True, False](xs, ctx)
        prefixes[Add, False, True](xs, ctx)
    var input = Static[.int32, 3]([7, 2, 5], ctx)
    assert_equal(indexed().sum().run(input), Int32(14))
    var failed = False
    try:
        _ = indexed().prefix[Add](2).run(input)
    except e:
        failed = "rows" in String(e)
    assert_true(failed)


def advance(var total: Int32, var x: Int16) -> Tuple[Int32, Float32]:
    return (total + Int32(x), Float32(total))


def scans(ctx: DeviceContext.Unknown) raises:
    var seeds = Static[.int32, 2]([10, 20], ctx)
    var x = Static[.int16, 6]([1, 2, 3, -4, 5, -6], ctx)
    var job = indexed().scan[advance, True](2)
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        var rejected = False
        try:
            _ = job.run(seeds, x)
        except e:
            rejected = "-O3" in String(e)
        assert_true(rejected)
    else:
        var (final, values) = job.run(seeds, x)
        var totals: List[Int32] = [16, 15]
        assert_equal(final.to_host(), totals)
        var expected: List[Float32] = [15, 13, 10, 19, 14, 20]
        assert_equal(values.to_host(), expected)
    var empty = asarray(List[Int16](), ctx)
    var (initial, none) = job.run(seeds, empty)
    assert_equal(initial.to_host(), seeds.to_host())
    assert_equal(none.size(), 0)
    var failed = False
    try:
        _ = indexed().scan[advance](1).run(seeds, x)
    except e:
        failed = "seed" in String(e)
    assert_true(failed)


def first_only() -> type_of(sum[.int32, 1]().take(1)):
    return sum[.int32, 1]().take(1)


def finish(var pair: Tuple[Int32, Int]) -> Int32:
    return pair[0] * 10 + Int32(pair[1])


comptime Pair = ProductMonoid[SIMDSumMonoid[.int32, 1], IntSumMonoid]


def contribution(x: Int32) -> Tuple[Int32, Int]:
    return (x, 1)


def aggregate() -> type_of(
    combine_all[Pair]().contramap(contribution).map(stage[finish]())
):
    return combine_all[Pair]().contramap(contribution).map(stage[finish]())


def summary() -> type_of((first_only() & count[Int32]()).map(stage[finish]())):
    return (first_only() & count[Int32]()).map(stage[finish]())


def quotient(var x: Int32) -> Int32:
    return 120 // x


def folds(ctx: DeviceContext.Unknown) raises:
    var values: List[Int32] = [1, 2, 3, 4, 5, 6]
    var x = asarray(Span(values), ctx)
    var combined = indexed().map(add(Int32(1))).fold_rows[summary](2)
    assert_equal(combined.run(values), [Int32(23), 53])
    var empty = asarray(Span(values)[:0], ctx)
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        for n in [len(values), 0]:
            var input = asarray(Span(values)[:n], ctx)
            var rejected = False
            try:
                _ = combined.run(input)
            except e:
                rejected = "row fold on Metal requires -O3" in String(e)
            assert_true(rejected)
        return
    var result = combined.run(x)
    assert_true(result.context() == ctx)
    assert_equal(result.to_host(), [Int32(23), 53])
    assert_equal(combined.run(empty).to_host(), [Int32(0), 0])
    # Pair state is local to one ordered fold. Only the finalized scalar
    # crosses the tensor boundary, even for a row with no contributions.
    var product = indexed().fold_rows[aggregate](2)
    assert_equal(product.run(values), [Int32(63), 153])
    assert_equal(product.run(x).to_host(), [Int32(63), 153])
    assert_equal(product.run(empty).to_host(), [Int32(0), 0])
    # The next item of either row would divide by zero.
    var raw: List[Int32] = [5, 0, 6, 0]
    var source = asarray(Span(raw), ctx)
    var guarded = indexed().map[quotient]().fold_rows[first_only](2)
    assert_equal(guarded.run(source).to_host(), [Int32(24), 20])
    # Only the right branch is live on the zeros. Moving the projection
    # above the pair would also divide on the right branch's inputs.
    var independent = indexed().fold_rows[head_and_size](2)
    assert_equal(independent.run(raw), [Int32(242), 202])
    assert_equal(independent.run(source).to_host(), [Int32(242), 202])


def reciprocal(x: Int32) -> Int32:
    return quotient(x)


def head_and_size() -> type_of(
    (first_only().contramap(reciprocal) & count[Int32]()).map(stage[finish]())
):
    return (first_only().contramap(reciprocal) & count[Int32]()).map(stage[finish]())
