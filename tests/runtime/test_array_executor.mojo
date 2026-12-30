"""A generic synchronous client with no MAX imports or device installation."""

from std.testing import assert_equal, assert_true
from fp.algebra import SIMDSumMonoid
from fp.arrays import (
    slot, stage, source, Backend, Executor, Execution, Exclusion, ParallelMonoid,
    Count, Compact, Dense, Scan, Prefix, Reduction, Above,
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


def client[E: Execution](mut executor: E) raises:
    var xs: List[Int32] = [0, 1, 2, 3]
    var length = slot().map[project]().count()
    assert_equal(executor.run(length, xs), 4)
    assert_equal(executor.explain(length, xs).known_count.value(), 4)
    assert_equal(executor.calibrate(length, xs).known_count.value(), 4)
    var n = slot().filter(Above(Int32(1))).map[project]().count()
    assert_equal(executor.run(n, xs), 2)
    var plan = slot()
    comptime assert type_of(plan) == type_of(slot[0]())
    var matches = slot[0]().select(Above(Int32(0)), stage[project]())
    var filtered = slot[0]().filter(Above(Int32(0)))
    assert_true(executor.calibrate(filtered, Compact(), xs).calibrated)
    var kept = executor.run(filtered, xs)
    assert_equal(len(kept), 3)
    assert_equal(kept[0], 1)
    assert_equal(kept[2], 3)
    var projected = filtered^.map[project]()
    var cutoff = Int16(1)
    var captured = slot().filter[higher](cutoff).filter[higher](Int16(2))
    cutoff = 4
    assert_equal(executor.run(captured, xs)[0], 3)
    assert_equal(executor.run(slot().filter[higher](cutoff), Count(), xs), 0)
    var custom = slot().filter[positive]().map[project]()
    assert_equal(executor.run(custom, xs)[1], 6)
    assert_equal(executor.run(slot().slice(1, 4).map[project](), xs)[2], 4)
    comptime assert type_of(projected) == type_of(matches)
    assert_equal(executor.run(projected, Compact(), xs)[0], 12)
    var guarded = slot().filter[positive]().filter[accepts]().map[project]().filter(Above(Int32(6)))
    assert_equal(executor.run(guarded, Count(), xs), 1)
    assert_equal(executor.run(guarded, xs)[0], 12)
    var middle = slot().drop(1).take(2)
    assert_equal(executor.run(middle, xs), [Int32(1), 2])
    assert_equal(executor.explain(middle, xs).upload_bytes, 8)
    var shorter: List[Int32] = [3, 4]
    assert_equal(executor.run(middle, shorter), [Int32(4)])
    assert_equal(len(executor.run(middle, List[Int32]())), 0)
    assert_equal(executor.run(slot().drop(Int.min).take(Int.max), xs), xs)
    assert_equal(executor.run(slot().drop(Int.max), Count(), xs), 0)
    assert_equal(executor.run(slot().take(Int.min), Count(), xs), 0)
    assert_true(executor.calibrate(middle, xs).calibrated)
    assert_true(executor.explain(slot().slice(1, 4).slice(0, 2), xs).calibrated)
    var dense = executor.run(plan, xs)
    comptime assert type_of(dense) == type_of(executor.run(plan, Dense(), xs))
    assert_true(executor.calibrate(plan, xs).calibrated)
    assert_true(executor.explain(plan, Dense(), xs).calibrated)
    _ = executor.run[type_of(plan).N, .int32](plan, Dense(), xs=xs)
    assert_equal(executor.run[type_of(plan).N, type_of(xs)](plan, Count(), xs), 4)
    assert_equal(executor.run(matches, Count(), xs), 3)
    assert_equal(executor.run(matches, Compact(), xs)[2], 4)
    assert_equal(executor.run(plan, Reduction[SmallSum](), xs), 6)
    var (sums, values) = executor.run(plan, Prefix[SmallSum](2), xs)
    assert_equal(sums[1], 5)
    assert_equal(values[2], 2)
    var total = slot().reduce[SmallSum]()
    assert_equal(executor.run(total, xs), 6)
    assert_equal(executor.explain(total, xs).download_bytes, 4)
    var suffix = slot().prefix[SmallSum, reverse=True, exclusive=True](rows=2)
    var (rsums, suffixes) = executor.run(suffix, xs)
    assert_equal(rsums, sums)
    assert_equal(suffixes, [Int32(1), 0, 3, 0])
    var none = List[Int32]()
    var (zeros, empty) = executor.run(suffix, none)
    assert_equal(zeros, [Int32(0), 0])
    assert_equal(len(empty), 0)
    for bad_rows in [0, 3]:
        var invalid = slot().prefix[SmallSum](bad_rows)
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
    assert_equal(executor.explain(plan, Reduction[SmallSum](), source(xs)).download_bytes, 4)
    assert_equal(executor.explain(plan, Prefix[SmallSum](2), source(xs)).download_bytes, 24)
    var report = executor.explain(plan, scan, seeds, source(xs))
    assert_equal(report.upload_bytes, 24)
    assert_equal(report.download_bytes, 16)
    var (finals, emitted) = executor.run(plan, scan, seeds, xs)
    assert_equal(finals[1], 7)
    assert_equal(emitted[3], 4)
    var reverse = slot().scan[step, reverse=True](rows=2)
    var (backward, prior) = executor.run(reverse, seeds, xs)
    var padded: List[Int32] = [-1, 1, 2, -1]
    var section = Span(padded)[1:3]
    assert_equal(executor.explain(plan, scan, section, xs).upload_bytes, 24)
    assert_equal(executor.run(plan, scan, section, xs)[0], finals)
    assert_equal(executor.run(reverse, section, Span(xs))[1], prior)
    assert_equal(backward, finals)
    assert_equal(prior, [Int16(2), 1, 5, 2])
    assert_equal(executor.explain(reverse, seeds, source(xs)).upload_bytes, 24)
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
                _ = executor.explain(plan, scan, seeds, source(xs))
            else:
                _ = executor.run(plan, scan, seeds, xs)
        except e:
            rejected = String(e) == "scan requires one seed per sequence"
        assert_true(rejected)
    xs[0] = 42
    assert_equal(dense[0], 0)
    var sliced = slot[0]().slice(1, 4, 2)
    assert_equal(executor.explain(sliced, Dense(), xs).upload_bytes, 12)


def main() raises:
    var ex = Executor()
    client(ex)
    public_zip(ex)
    calibrate(ex)
    var xs: List[Int32] = [1, 2]
    ex.force = Backend.device
    assert_true(ex.explain(slot[0](), Dense(), xs).device == Exclusion.context)
    var failed = False
    try:
        _ = ex.run(slot[0](), Dense(), xs)
    except:
        failed = True
    assert_true(failed)
    from fp.arrays import add
    var chained = slot[0]().select(Above(Int32(0)), stage[project]()).map(add(Int32(2)))
    var data: List[Int32] = [0, 3, 0, 6]
    ex.force = None
    assert_equal(ex.run(chained, Count(), source(data)), 2)
    var output = ex.run(chained, Compact(), source(data))
    assert_equal(output[0], 6)
    assert_equal(output[1], 4)


def calibrate[E: Execution](mut ex: E) raises:
    from fp.arrays import add, multiply
    var xs: List[Int32] = [0, 1, 2, 3]
    var data = source(xs)
    var job = slot[0]()
    var branches = slot[0]().fork[True](add(Int32(2)), multiply(Int32(3)))
    assert_true(ex.calibrate(branches, xs).calibrated)
    assert_true(ex.explain(branches, Dense(), data).calibrated)
    assert_true(ex.explain(branches, xs).calibrated)
    var (left, right) = ex.run(branches, data)
    assert_equal(left[3], 5)
    assert_equal(right[3], 9)
    var selection = slot[0]().select(Above(Int32(1)), add(Int32(5)))
    var mapped = slot[0]().filter(Above(Int32(1))).map(add(Int32(5)))
    assert_true(ex.calibrate(mapped, data).calibrated)
    assert_true(ex.explain(selection, Compact(), xs).calibrated)
    assert_true(not ex.explain(selection, Count(), data).calibrated)
    assert_true(ex.calibrate(selection, Count(), data).calibrated)
    var counter = mapped^.count()
    assert_true(ex.explain(counter, xs).calibrated)
    assert_true(ex.calibrate(counter, data).calibrated)
    assert_equal(ex.run(counter, xs), 2)
    assert_equal(ex.run(selection, Count(), data), 2)
    assert_equal(ex.run(selection, Compact(), data)[0], 7)
    var none = slot[0]().select(Above(Int32.max), add(Int32(5)))
    var known = ex.calibrate(none, Compact(), data)
    assert_true(not known.calibrated)
    assert_equal(known.known_count.value(), 0)
    assert_equal(ex.calibrate(job, Count(), xs).known_count.value(), 4)
    assert_true(ex.calibrate(job, Reduction[SmallSum](), data).calibrated)
    assert_true(ex.explain(slot().reduce[SmallSum](), xs).calibrated)
    assert_true(ex.calibrate(slot().prefix[SmallSum](2), xs).calibrated)
    assert_true(ex.explain(job, Prefix[SmallSum](2), xs).calibrated)
    assert_true(not ex.explain(job, Prefix[SmallSum](1), data).calibrated)
    var scan = Scan[Int32, Int32, Int16, step](2)
    var seeds: List[Int32] = [1, 2]
    for valid in [True, False]:
        var error = String()
        try:
            _ = ex.calibrate(job, scan, seeds, xs)
        except e:
            error = String(e)
        var attached = String()
        try:
            _ = ex.calibrate(slot().scan[step](rows=2), Span(seeds), xs)
        except e:
            attached = String(e)
        assert_equal(attached, error)
        if valid:
            assert_equal(error, "calibration requires an identifiable managed workload")
        else:
            assert_equal(error, "scan requires one seed per sequence")
        _ = seeds.pop()


def public_zip[E: Execution](mut ex: E) raises:
    from fp.arrays import convert, subtract, positive_quotient
    var xs: List[Int16] = [4, 2, -1, 8, 99]
    var ys: List[Int32] = [1, 2, 1, 3]
    var job = slot[0]().map(convert[.int16, .int32]()).zip_with(
        slot[1](), subtract[.int32]()
    ).select(Above(Int32(0)), positive_quotient(Int32(60)))
    var info = ex.calibrate(job, xs, ys)
    assert_equal(ex.explain(job, xs, source(ys)).download_bytes, info.download_bytes)
    assert_true(info.calibrated)
    assert_equal(info.length, 4)
    assert_equal(info.upload_bytes, 24)
    assert_true(ex.explain(job, Compact(), source(xs), source(ys)).calibrated)
    assert_equal(ex.explain(job, Compact(), source(xs), ys).scalar_cost, info.scalar_cost)
    assert_equal(ex.run(slot[0]().zip_with(slot[1](), subtract[.int32]()), Dense(), ys, ys)[1], 0)
    assert_equal(ex.run(job, Count(), xs, source(ys)), 2)
    var values = ex.run(job, xs, ys)
    comptime assert type_of(values) == List[Int32]
    xs[0] = 0
    assert_equal(len(values), 2)
    assert_equal(values[0], 20)
    assert_equal(values[1], 12)
