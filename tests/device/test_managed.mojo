"""Exercise placement and guarded projection through owned host results."""

from std.testing import assert_equal, assert_true
from max.gpu.host import DeviceContext
from fp.arrays import slot, stage, Count, Compact, Above, Prefix, Reduction, scan
from fp.arrays import Dense, convert, multiply, add, subtract, positive_quotient, square_root, absolute, square
from fp_gpu import Backend, Executor, source
from test_expression_host import evaluate, divide_into, shared_job, check_widths, check_guards
from test_public_algebra import Bounded


def step(var a: Int32, var b: Int32) -> Tuple[Int32, Int16]:
    return (a*2 + b, Int16(a))


def main() raises:
    var ctx = DeviceContext()
    check_estimates(ctx)
    var ex = Executor(ctx)
    var xs: List[Int16] = [0, 2, 0, 3, 4]
    var job = slot[0]().filter(Above[.int16](0)).map[divide_into](Int32(60))
    var empty = List[Int16]()
    assert_equal(ex.run(job, Count(), source(empty)), 0)
    assert_equal(len(ex.run(job, empty)), 0)
    # Inspection uses native sizes without reserving any resource.
    from fp_gpu import CompactWorkspace
    from std.sys.info import size_of
    var spec = CompactWorkspace[.int16, .int32].requirements(len(xs))
    var info = ex.explain(job, source(xs))
    assert_equal(info.scratch_bytes, spec.scratch * size_of[Int64]())
    assert_equal(info.download_bytes, spec.answer * size_of[Int64]() + spec.output * size_of[Int32]())
    assert_equal(len(ex._store.slots), 0)
    assert_equal(ex._store.traffic.waits, 0)
    for backend in [Backend.scalar, Backend.device]:
        ex.force = backend
        assert_equal(ex.explain(job, Count(), source(xs)).download_bytes, 8)
        assert_equal(ex.run(job, Count(), source(xs)), 3)
        var filtered = slot[0]().filter(Above[.int16](0))
        assert_equal(ex.run(filtered, Count(), xs), 3)
        assert_equal(ex.run(filtered, Compact(), xs)[1], 3)
        var total = slot().filter(Above(Int16(0))).map[divide_into](Int32(60)).combine_all[Bounded]()
        assert_equal(ex.run(total, xs), 65)
        assert_equal(ex.run(total, Span(xs)[:1]), 0)
        var values = ex.run(job, xs)
        assert_equal(len(values), 3)
        assert_equal(values[0], 30)
        assert_equal(values[1], 20)
        assert_equal(values[2], 15)

        var ys: List[Int32] = [1, 2, 3, 4, 5, 6]
        var window = slot().drop(1).take(Int.max).slice(0, 5, 2).drop(1).take(2)
        assert_equal(ex.explain(window, ys).upload_bytes, 12)
        assert_equal(ex.run(window, ys), [Int32(4), 6])
        var plain = slot[0]()
        var reduction = Reduction[Bounded]()
        assert_true(ex.explain(plain, reduction, source(ys)).scratch_bytes > 0)
        assert_equal(ex.run(plain, reduction, source(ys)), 21)
        var prefix = Prefix[Bounded, reverse=True, exclusive=True](2)
        assert_equal(evaluate(ex, slot().reduce[Bounded](), ys), 21)
        var suffix = slot().prefix[Bounded, reverse=True, exclusive=True](2)
        var (expected, remaining) = evaluate(ex, suffix, ys)
        var waits = ex._store.traffic.waits
        var (totals, ranks) = ex.run(plain, prefix, source(ys))
        assert_equal(totals, expected)
        assert_equal(ranks, remaining)
        assert_equal(totals[1], 15)
        assert_equal(ranks[0], 5)
        assert_equal(ranks[5], 0)
        var transition = scan[step](2)
        var starts: List[Int32] = [1, 2]
        var (finals, output) = ex.run(plain, transition, starts, ys)
        assert_equal(finals[0], 19)
        assert_equal(finals[1], 48)
        assert_equal(output[4], 8)
        assert_equal(ex._store.traffic.waits - waits, 2 if backend == Backend.device else 0)
        var complete = slot().scan[step](rows=2)
        var (last, seen) = evaluate(ex, complete, Span(starts), source(ys))
        assert_equal(last, finals)
        assert_equal(seen, output)
        var failed = False
        try:
            _ = ex.explain(plain, Prefix[Bounded](4), source(ys))
        except:
            failed = True
        assert_true(failed)

    var many = List[Int16](length=1025, fill=2)
    ex.force = Backend.simd
    assert_equal(ex.run(job, Count(), source(many)), len(many))
    assert_equal(ex.run(job, Compact(), source(many))[1024], 30)
    ex.force = Backend.scalar
    var none = List[Int32]()
    var (zeros, no_ranks) = ex.run(slot[0](), Prefix[Bounded](2), source(none))
    assert_equal(zeros[0], 0)
    assert_equal(len(no_ranks), 0)

    ex.force = None
    var never = slot[0]().select(Above[.int16](Int16.max), stage[divide_into](Int32(60)))
    var plan = ex.explain(never, Compact(), source(many))
    assert_equal(plan.known_count.value(), 0)
    assert_equal(plan.upload_bytes + plan.download_bytes + plan.scratch_bytes, 0)
    assert_equal(len(ex.run(never, Compact(), source(many))), 0)
    var shape = slot[0]().slice(0, 5).map(stage[divide_into](Int32(1))).slice(1, 4, 2)
    assert_equal(ex.run(shape, Count(), source(xs)), 2)

    ex.force = Backend.device
    check_widths(ex, Backend.device)
    check_guards(ex, Backend.device)
    var arithmetic = slot[0]().map(convert[.int16, .int32]()).map(multiply(Int32(2))).map(
        subtract(Int32(4))
    ).zip_with(slot[1](), add[.int32]()).map(positive_quotient(Int32(60)))
    var offsets: List[Int32] = [1, 0, 4, 1]
    var answer = ex.run(arithmetic, Dense(), xs, offsets)
    assert_equal(answer[0], 0)
    assert_equal(answer[1], 0)
    assert_equal(answer[2], 0)
    assert_equal(answer[3], 20)
    var fs: List[Float32] = [-2, 4, -3]
    var roots = slot[0]().map(absolute[.float32]()).map(square[.float32]()).map(square_root[.float32]())
    assert_equal(ex.run(roots, Dense(), fs)[2], 3.0)

    var rhs = List[Int32](length=1031, fill=1)
    var current = ex.upload(rhs)
    ex.finish()
    var start = ex._store.traffic.copy()
    var matches = shared_job(ex, source(rhs, current), Backend.device, 1)
    assert_equal(ex._store.traffic.uploaded - start.uploaded, 3*2*len(rhs))
    assert_equal(ex._store.traffic.downloaded - start.downloaded, 4*(len(rhs)+matches)+16)
    assert_equal(ex._store.traffic.waits - start.waits, 4)

    ex.force = None
    var skipped = slot[0]().map(positive_quotient(Int32(60))).select(Above(Int32(60)), add(Int32(0)))
    var proof = ex.explain(skipped, Count(), source(rhs, current))
    assert_equal(proof.known_count.value(), 0)
    assert_equal(proof.upload_bytes + proof.download_bytes + proof.scratch_bytes, 0)
    var done = ex._store.traffic.copy()
    assert_equal(ex.run(skipped, Count(), source(rhs, current)), 0)
    assert_equal(len(ex.run(skipped, Compact(), source(rhs, current))), 0)
    assert_equal(ex._store.traffic.waits, done.waits)
    assert_equal(ex._store.traffic.downloaded, done.downloaded)
    assert_equal(ex._store.traffic.uploaded, done.uploaded)

    ex.force = Backend.device
    for hits in [0, 2, 4]:
        var items = List[Int16](length=4, fill=0)
        for i in range(hits):
            items[i] = Int16(i+1)
        var before = ex._store.traffic.copy()
        var kept = ex.run(job, Compact(), source(items))
        assert_equal(len(kept), hits)
        for i in range(len(kept)):
            assert_equal(kept[i], Int32(60 // (i+1)))
        assert_equal(ex._store.traffic.uploaded - before.uploaded, 2*len(items))
        assert_equal(ex._store.traffic.downloaded - before.downloaded, 8 + 4*hits)
        assert_equal(ex._store.traffic.waits - before.waits, 1 + Int(hits > 0))


def check_estimates(ctx: DeviceContext[]) raises:
    from fp.arrays import DenseCosts
    var ex = Executor(ctx)
    ex.tuning.interpolate = True
    var xs = List[Int32](length=1536, fill=1)
    var mirror = ex.upload(xs)
    ex.finish()
    var data = source(xs, mirror)
    var rates = DenseCosts(10, 8, 1, 0, 0, 0, 0)
    var zip = slot[0]().zip_with(slot[1](), add[.int32]())
    var mixed = ex.explain(zip, Dense(), data, source(xs))
    ex.tuning.record(mixed, rates)
    var swapped = ex.explain(zip, Dense(), source(xs), data)
    assert_equal(mixed.upload_bytes, swapped.upload_bytes)
    assert_true(not swapped.calibrated)
    assert_true(ex.explain(zip, Dense(), data, source(xs)).calibrated)
    var before = ex._store.traffic.copy()
    for n in [128, 384]:
        var part = slot[0]().slice(0, 3*n, 3)
        ex.tuning.record(ex.explain(part, Dense(), data), rates)
    # The uploaded bytes are zero for both equally long mirrored slices.
    var mismatch = slot[0]().slice(0, 256, 2)
    assert_true(not ex.explain(mismatch, Dense(), data).calibrated)
    var job = slot[0]().slice(0, 768, 3)
    var info = ex.explain(job, Dense(), data)
    assert_true(info.estimate_source() == .interpolated and info.waits())
    assert_true(not ex.explain(job, Dense(), source(xs)).device_cost)
    var different = slot[0]().slice(0, 512, 2)
    assert_true(not ex.explain(different, Dense(), data).device_cost)
    ex.force = Backend.scalar
    assert_true(ex.explain(job, Dense(), data).decision.backend == Backend.scalar)
    ex.force = None
    assert_equal(ex._store.traffic.waits, before.waits)
    assert_equal(ex._store.traffic.uploaded, before.uploaded)
    assert_equal(ex._store.traffic.downloaded, before.downloaded)
    assert_equal(ex._store.traffic.allocations, before.allocations)
    assert_equal(ex._store.traffic.pinned, before.pinned)
    assert_equal(ex.run(job, Dense(), data)[255], 1)
    assert_equal(ex._store.traffic.waits, before.waits + 1)
    assert_equal(ex._store.traffic.uploaded, before.uploaded)
    var measured = ex.calibrate(job, Dense(), data)
    assert_true(measured.calibrated and measured.device_cost)
    assert_true(not ex.force and not ex.costs)
    assert_true(ex._store.traffic.waits > before.waits + 1)
    assert_equal(ex._store.traffic.uploaded, before.uploaded)
    var after = ex._store.traffic.copy()
    assert_equal(ex.explain(job, Dense(), data).device_cost, measured.device_cost)
    assert_equal(ex._store.traffic.waits, after.waits)
    var reduced = Reduction[Bounded]()
    ex.tuning.scratch_limit = 0
    var limited = ex.calibrate(slot[0](), reduced, data)
    assert_true(limited.calibrated and not limited.device_cost)
    assert_equal(ex._store.traffic.waits, after.waits)
    ex.tuning.scratch_limit = Int.max
    assert_true(not ex.explain(slot[0](), reduced, data).device_cost)
    var allowed = ex.calibrate(slot[0](), reduced, data)
    assert_true(allowed.device_cost)
    assert_true(ex._store.traffic.waits > after.waits)
    assert_equal(ex.run(slot[0](), reduced, data), 1536)
    for n in [128, 384]:
        var ys = List[Int32](length=n, fill=2)
        ex.tuning.record(ex.explain(zip, Dense(), data, source(ys)), rates)
    var ys = List[Int32](length=256, fill=2)
    var estimate = ex.explain(zip, Dense(), data, source(ys))
    assert_true(estimate.estimate_source() == .interpolated and estimate.waits())
    assert_true(not ex.explain(zip, Dense(), source(ys), data).device_cost)
    var staged = ex._store.traffic.copy()
    assert_equal(ex.run(zip, Dense(), data, ys)[255], 3)
    assert_equal(ex._store.traffic.uploaded - staged.uploaded, 256 * 4)
    assert_equal(ex._store.traffic.waits - staged.waits, 1)
