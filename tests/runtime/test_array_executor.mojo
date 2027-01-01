"""A generic synchronous client with no MAX imports or device installation."""

from std.testing import assert_equal, assert_true
from fp.algebra import SIMDSumMonoid
from fp.arrays import (
    indexed, Backend, Executor, Exclusion, ParallelMonoid,
    Count, Scan, Prefix, Reduction, Above,
)


struct SmallSum(ParallelMonoid):
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def step(var a: Int32, var b: Int32) -> Tuple[Int32, Int16]:
    return (a + b, Int16(a))


def higher(var x: Int32, var limit: Int16) -> Bool:
    return x > Int32(limit)


def positive(var x: Int32) -> Bool:
    return x > 0


def project(var x: Int32) -> Int32:
    return 12 // x


def accepts(var x: Int32) -> Bool:
    return 12 // x > 4


def client(mut executor: Executor) raises:
    var xs: List[Int32] = [0, 1, 2, 3]
    var exists = indexed().any(Above(Int32.max))
    assert_true(not exists.run(xs))
    assert_true(indexed().all(Above(Int32(0))).run(Span(xs)[1:]))
    assert_true(not indexed().all(Above(Int32(0))).run(xs))
    # A proven result cannot bypass slice validation.
    var invalid_slice = False
    try:
        _ = indexed().slice(0, 5).any(Above(Int32.max)).run(xs)
    except:
        invalid_slice = True
    assert_true(invalid_slice)
    var length = indexed().map[project]().count()
    assert_equal(length.run(xs), 4)
    assert_equal(executor.run(length, xs), 4)
    assert_equal(executor.explain(length, xs).known_count.value(), 4)
    var n = indexed().filter(Above(Int32(1))).map[project]().count()
    assert_equal(n.run(Span(xs)), 2)
    assert_equal(executor.run(n, xs), 2)
    var plan = indexed()
    comptime assert type_of(plan) == type_of(indexed[0]())
    var matches = indexed[0]().filter(Above(Int32(0))).map[project]()
    var filtered = indexed[0]().filter(Above(Int32(0)))
    var kept = executor.run(filtered, xs)
    assert_equal(len(kept), 3)
    assert_equal(kept[0], 1)
    assert_equal(kept[2], 3)
    var projected = filtered^.map[project]()
    var cutoff = Int16(1)
    var captured = indexed().filter[higher](cutoff).filter[higher](Int16(2))
    cutoff = 4
    assert_equal(executor.run(captured, xs)[0], 3)
    assert_equal(executor.run(indexed().filter[higher](cutoff), Count(), xs), 0)
    var custom = indexed().filter[positive]().map[project]()
    assert_equal(executor.run(custom, xs)[1], 6)
    assert_equal(executor.run(indexed().slice(1, 4).map[project](), xs)[2], 4)
    comptime assert type_of(projected) == type_of(matches)
    assert_equal(executor.run(projected, xs)[0], 12)
    var guarded = indexed().filter[positive]().filter[accepts]().map[project]().filter(Above(Int32(6)))
    assert_equal(executor.run(guarded, Count(), xs), 1)
    assert_equal(executor.run(guarded, xs)[0], 12)
    var middle = indexed().drop(1).take(2)
    assert_equal(executor.run(middle, xs), [Int32(1), 2])
    var shorter: List[Int32] = [3, 4]
    assert_equal(executor.run(middle, shorter), [Int32(4)])
    assert_equal(len(executor.run(middle, List[Int32]())), 0)
    assert_equal(executor.run(indexed().drop(Int.min).take(Int.max), xs), xs)
    assert_equal(executor.run(indexed().drop(Int.max), Count(), xs), 0)
    assert_equal(executor.run(indexed().take(Int.min), Count(), xs), 0)
    var dense = executor.run(plan, xs)
    comptime assert type_of(dense) == type_of(plan.run(xs))
    assert_equal(plan.run(xs), dense)
    assert_equal(executor.run(plan, Count(), xs), 4)
    assert_equal(executor.run(matches, Count(), xs), 3)
    assert_equal(executor.run(matches, xs)[2], 4)
    assert_equal(executor.explain(plan, Reduction[SmallSum](), xs).length, 4)
    assert_equal(executor.run(plan, Reduction[SmallSum](), xs), 6)
    assert_equal(executor.explain(plan, Prefix[SmallSum](2), xs).length, 4)
    var (sums, values) = executor.run(plan, Prefix[SmallSum](2), xs)
    assert_equal(sums[1], 5)
    assert_equal(values[2], 2)
    var total = indexed().reduce[SmallSum]()
    assert_equal(total.run(xs), 6)
    assert_equal(executor.run(total, xs), 6)
    var suffix = indexed().prefix[SmallSum, reverse=True, exclusive=True](rows=2)
    var (rsums, suffixes) = executor.run(suffix, xs)
    assert_equal(suffix.run(xs)[0], sums)
    assert_equal(rsums, sums)
    assert_equal(suffixes, [Int32(1), 0, 3, 0])
    var none = List[Int32]()
    var (zeros, empty) = executor.run(suffix, none)
    assert_equal(zeros, [Int32(0), 0])
    assert_equal(len(empty), 0)
    for bad_rows in [0, 3]:
        var invalid = indexed().prefix[SmallSum](bad_rows)
        var failed = False
        try:
            _ = executor.run(invalid, xs)
        except e:
            failed = String(e) == "expected a positive number of equal-length rows"
        assert_true(failed)
    var rejected = False
    try:
        _ = executor.run(total, none)
    except:
        rejected = True
    assert_true(rejected)
    var seeds: List[Int32] = [1, 2]
    var scan = Scan[Int32, Int32, Int16, step](2)
    assert_equal(executor.explain(plan, scan, seeds, xs).length, 4)
    var (finals, emitted) = executor.run(plan, scan, seeds, xs)
    assert_equal(finals[1], 7)
    assert_equal(emitted[3], 4)
    var reverse = indexed().scan[step, reverse=True](rows=2)
    var (backward, prior) = executor.run(reverse, seeds, xs)
    var padded: List[Int32] = [-1, 1, 2, -1]
    var section = Span(padded)[1:3]
    assert_equal(executor.explain(plan, scan, section, xs).length, 4)
    assert_equal(executor.run(plan, scan, section, xs)[0], finals)
    assert_equal(plan.run(xs), dense)
    assert_equal(executor.run(reverse, section, Span(xs))[1], prior)
    assert_equal(reverse.run(section, Span(xs))[1], prior)
    assert_equal(backward, finals)
    assert_equal(prior, [Int16(2), 1, 5, 2])
    seeds[0] = 5
    var (empty_finals, emissions) = executor.run(reverse, seeds, none)
    assert_equal(empty_finals, seeds)
    assert_equal(len(emissions), 0)
    assert_equal(executor.run(reverse, seeds, xs)[0][0], 6)
    _ = seeds.pop()
    for inspect in [True, False]:
        var rejected = False
        try:
            if inspect:
                _ = executor.explain(plan, scan, seeds, xs)
            else:
                _ = executor.run(plan, scan, seeds, xs)
        except e:
            rejected = String(e) == "scan requires one seed per sequence"
        assert_true(rejected)
    xs[0] = 42
    assert_equal(dense[0], 0)
    var sliced = indexed[0]().slice(1, 4, 2)
    assert_equal(executor.explain(sliced, xs).length, 2)


def main() raises:
    var ex = Executor()
    client(ex)
    public_zip(ex)
    var xs: List[Int32] = [1, 2]
    ex.force = Backend.simd
    assert_true(ex.explain(indexed[0](), xs).simd == Exclusion.layout)
    var failed = False
    try:
        _ = ex.run(indexed[0](), xs)
    except:
        failed = True
    assert_true(failed)
    from fp.arrays import add
    var chained = indexed[0]().filter(Above(Int32(0))).map[project]().map(add(Int32(2)))
    var data: List[Int32] = [0, 3, 0, 6]
    ex.force = None
    assert_equal(ex.run(chained, Count(), data), 2)
    var output = ex.run(chained, data)
    assert_equal(output[0], 6)
    assert_equal(output[1], 4)


def public_zip(mut ex: Executor) raises:
    from fp.arrays import convert, subtract, positive_quotient
    var xs: List[Int16] = [4, 2, -1, 8, 99]
    var ys: List[Int32] = [1, 2, 1, 3]
    var job = indexed[0]().map(convert[.int16, .int32]()).zip_with(
        indexed[1](), subtract[.int32]()
    ).filter(Above(Int32(0))).map(positive_quotient(Int32(60)))
    var info = ex.explain(job, xs, ys)
    assert_equal(info.length, 4)
    assert_equal(ex.run(indexed[0]().zip_with(indexed[1](), subtract[.int32]()), ys, ys)[1], 0)
    assert_equal(ex.run(job, Count(), xs, ys), 2)
    var values = ex.run(job, xs, ys)
    comptime assert type_of(values) == List[Int32]
    assert_equal(job.run(xs, Span(ys)), values)
    xs[0] = 0
    assert_equal(len(values), 2)
    assert_equal(values[0], 20)
    assert_equal(values[1], 12)
