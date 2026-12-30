"""Profiles are specific to the measured workload and cannot grant capability."""

from std.testing import assert_equal, assert_true
from fp.arrays import Executor, Execution, Backend, EstimateSource, Tuning, Costs, slot, Dense, add, multiply
from fp.arrays._execution import _Settings
from fp.arrays._plan import _Node
from fp.arrays._actions import _Action


def main() raises:
    check_custom()
    check_membership()
    check_interpolation()
    check_density()
    check_uses()
    check_zip_estimates()
    check_calibration()
    check_failure()
    var ex = Executor()
    var xs = List[Int32](length=128, fill=1)
    var job = slot[0]().map(add(Int32(4)))
    var info = ex.explain(job, Dense(), xs)
    assert_true(not info.calibrated)
    assert_true(info.estimate_source() == EstimateSource.absent)
    assert_true(not info.interpolation_bounds())
    var rates = Costs(5, 2, 0, 1, 2, 3, 4)
    ex.tuning.record(info, rates, compilation=1000)
    ex.tuning.uses = 4
    var tuned = ex.explain(job, Dense(), xs)
    assert_true(tuned.estimate_source() == .exact)
    assert_true(tuned.calibrated and tuned.decision.backend == Backend.simd)
    assert_equal(tuned.preparation_cost, 250.0)
    assert_equal(tuned.movement_cost, 1536.0)
    assert_equal(tuned.device_cost.value(), 1793.0)
    assert_equal(ex.run(job, Dense(), xs)[100], 5)
    var other = slot[0]().map(multiply(Int32(4)))
    assert_true(not ex.explain(other, Dense(), xs).calibrated)
    xs.append(1)
    assert_true(not ex.explain(job, Dense(), xs).calibrated)
    ex.tuning.record(ex.explain(job, Dense(), xs), Costs(8, 9, 0, 0, 0, 0, 0))
    assert_equal(ex.explain(job, Dense(), xs).scalar_cost.value(), 129.0 * 8)
    xs.resize(128, 0)
    rates.scalar = 1
    ex.tuning.record(info, rates)
    assert_true(ex.explain(job, Dense(), xs).decision.backend == Backend.scalar)
    xs.append(1)
    assert_equal(ex.explain(job, Dense(), xs).scalar_cost.value(), 129.0 * 8)
    xs.resize(128, 0)
    ex.costs = Costs(5, 0, 1, 1, 1, 1, 1)
    assert_true(ex.explain(job, Dense(), xs).decision.backend == Backend.simd)
    ex.force = Backend.scalar
    assert_true(ex.explain(job, Dense(), xs).decision.backend == Backend.scalar)
    ex.tuning.uses = 0
    var rejected = False
    try:
        _ = ex.run(job, Dense(), xs)
    except:
        rejected = True
    assert_true(rejected)

def check_interpolation() raises:
    var ex = Executor()
    var job = slot[0]().map(add(Int32(1)))
    var xs = List[Int32](length=384, fill=1)
    var slow = Costs(12, 4, 1, 1, 0, 4, 2)
    var fast = Costs(4, 8, 3, 3, 0, 8, 6)
    ex.tuning.record(ex.explain(job, Dense(), xs), fast, compilation=60)
    xs.resize(128, 1)
    ex.tuning.record(ex.explain(job, Dense(), xs), slow, compilation=20)
    xs.resize(256, 1)
    assert_true(not ex.explain(job, Dense(), xs).scalar_cost)
    ex.tuning.interpolate = True
    ex.tuning.uses = 2
    var mid = ex.explain(job, Dense(), xs)
    # Average the completed costs at 128 and 384, not the per-item rates.
    assert_true(mid.estimate_source() == .interpolated)
    assert_equal(mid.interpolation_bounds().value(), (128, 384))
    assert_true(not mid.calibrated and mid.decision.backend == Backend.scalar)
    assert_equal(mid.scalar_cost.value(), 1536.0)
    assert_equal(mid.simd_cost.value(), 1792.0)
    assert_equal(mid.movement_cost, 2048.0)
    assert_equal(mid.preparation_cost, 20.0)
    assert_equal(mid.device_cost.value(), 2718.0)
    assert_equal(ex.run(job, Dense(), xs)[255], 2)
    assert_true(not ex.explain(slot[0]().map(multiply(Int32(1))), Dense(), xs).scalar_cost)
    # A closer lower neighbour changes the interval.
    xs.resize(192, 1)
    ex.tuning.record(ex.explain(job, Dense(), xs), fast)
    xs.resize(256, 1)
    assert_equal(ex.explain(job, Dense(), xs).scalar_cost.value(), 1024.0)
    ex.tuning.record(mid, slow)
    var exact = ex.explain(job, Dense(), xs)
    assert_true(exact.calibrated and exact.decision.backend == Backend.simd)
    assert_true(not exact.interpolation_bounds())
    ex.costs = fast.copy()
    assert_true(ex.explain(job, Dense(), xs).estimate_source() == .supplied)
    assert_true(not ex.explain(job, Dense(), xs).calibrated)
    ex.costs = None
    for n in [64, 512]:
        xs.resize(n, 1)
        assert_true(not ex.explain(job, Dense(), xs).scalar_cost)


def check_density() raises:
    from fp.arrays import Compact, AtLeast, source
    var ex = Executor()
    ex.tuning.interpolate = True
    var all = slot[0]().select(AtLeast(Int32.min), add(Int32(0)))
    var some = slot[0]().select(AtLeast(Int32(0)), add(Int32(0)))
    for n in [128, 384]:
        var xs = List[Int32](length=n, fill=1)
        ex.tuning.record(ex.explain(all, Compact(), source(xs)), Costs(1, 2, 3, 0, 0, 0, 0))
    var lower = List[Int32](length=128, fill=1)
    var different = ex.explain(some, Compact(), source(lower))
    assert_true(not different.calibrated)
    ex.tuning.record(different, Costs(9, 8, 7, 0, 0, 0, 0))
    assert_equal(ex.explain(all, Compact(), source(lower)).scalar_cost.value(), 128.0)
    assert_equal(ex.explain(some, Compact(), source(lower)).scalar_cost.value(), 1152.0)
    var xs = List[Int32](length=256, fill=1)
    assert_true(ex.explain(all, Compact(), source(xs)).scalar_cost)
    # The identical observed length of these two results is invisible to inspection.
    assert_true(not ex.explain(some, Compact(), source(xs)).scalar_cost)
    assert_equal(len(ex.run(some, Compact(), source(xs))), len(xs))


def check_uses() raises:
    from fp.arrays import source
    var ex = Executor()
    var xs = List[Int32](length=9, fill=1)
    var left = slot[0]().slice(0, 8, 2)
    var right = slot[0]().slice(1, 9, 2)
    var job = left^.zip_with(right^, add[.int32]())
    var swapped = slot[0]().slice(1, 9, 2).zip_with(slot[0]().slice(0, 8, 2), add[.int32]())
    var info = ex.explain(job, Dense(), xs)
    var other = ex.explain(swapped, Dense(), xs)
    assert_equal(info.upload_bytes, other.upload_bytes)
    assert_equal(info.upload_bytes, 32)
    ex.tuning.record(info, Costs(3, 2, 1, 0, 0, 0, 0))
    assert_true(ex.explain(job, Dense(), xs).calibrated)
    assert_true(not ex.explain(swapped, Dense(), xs).calibrated)
    var zip = slot[0]().zip_with(slot[1](), add[.int32]())
    var both = ex.explain(zip, Dense(), source(xs), source(xs))
    ex.tuning.record(both, Costs(1, 2, 3, 0, 0, 0, 0))
    assert_true(ex.explain(zip, Dense(), source(xs), source(xs)).calibrated)

    # Slot order differs from leaf order. Two overlapping uses of slot
    # two share an upload, while unused slot zero contributes nothing.
    var sparse = slot[2]().slice(1, 8, 2).zip_with(
        slot[1]().slice(1, 5), add[.int32]()
    ).zip_with(slot[2]().slice(3, 7), add[.int32]())
    var blank = List[Int32]()
    var report = ex.explain(sparse, blank, xs, xs)
    assert_equal(report.upload_bytes, (7 + 4) * 4)
    ex.tuning.record(report, Costs(3, 2, 1, 0, 0, 0, 0))
    assert_true(ex.explain(sparse, xs, xs, xs).calibrated)
    assert_equal(ex.run(sparse, blank, xs, xs)[3], 3)


def check_calibration() raises:
    from fp.arrays import source
    var ex = Executor()
    var xs = List[Int32](length=129, fill=1)
    var job = slot[0]().map(add(Int32(4)))
    assert_equal(ex.run(job, Dense(), xs)[128], 5)
    assert_true(not ex.explain(job, Dense(), xs).calibrated)
    var info = ex.calibrate(job, Dense(), xs)
    assert_true(info.calibrated and info.scalar_cost and info.simd_cost)
    assert_true(not info.device_cost)
    assert_equal(info.movement_cost, 0.0)
    assert_equal(ex.explain(job, Dense(), xs).scalar_cost, info.scalar_cost)
    var zip = slot[0]().zip_with(slot[1](), add[.int32]())
    assert_true(ex.calibrate(zip, Dense(), source(xs), source(xs)).calibrated)
    ex.force = Backend.scalar
    var failed = False
    try:
        _ = ex.calibrate(job, Dense(), xs)
    except:
        failed = True
    assert_true(failed and ex.force.value() == Backend.scalar)
    assert_equal(ex.explain(job, Dense(), xs).scalar_cost, info.scalar_cost)
    ex.force = None
    xs.resize(1, 0)
    assert_true(not ex.calibrate(job, Dense(), xs).simd_cost)
    xs.resize(0, 0)
    assert_true(not ex.calibrate(job, Dense(), xs).calibrated)
    # Unknown thin functions are rejected before any callback can run.
    from fp.arrays import stage
    xs.append(0)
    failed = False
    try:
        _ = ex.calibrate(slot[0]().map(stage[reciprocal]()), Dense(), xs)
    except e:
        failed = String(e) == "calibration requires an identifiable managed workload"
    assert_true(failed)


def reciprocal(var x: Int32) -> Int32:
    return 1 // x


# An accelerator failure after host timings must not publish a partial sample.
@fieldwise_init
struct FailingAccelerator(Execution):
    comptime _Admits[N: _Node, A: _Action] = True
    var tuning: Tuning

    def _settings(self) raises -> _Settings:
        return _Settings("test", None, None)

    def _tuning(ref self) -> ref[self] Tuning:
        return self.tuning


def check_failure() raises:
    var ex = FailingAccelerator(Tuning())
    var xs = List[Int32](length=129, fill=1)
    var job = slot[0]()
    var report = ex.explain(job, Dense(), xs)
    ex.tuning.record(report, Costs(4, 3, 2, 1, 1, 0, 0))
    var failed = False
    try:
        _ = ex.calibrate(job, Dense(), xs)
    except e:
        failed = String(e) == "executor has no accelerator"
    assert_true(failed)
    assert_equal(ex.explain(job, Dense(), xs).scalar_cost.value(), 516.0)


def check_zip_estimates() raises:
    from fp.arrays import source
    var ex = Executor()
    var xs = List[Int32](length=1024, fill=2)
    var zip = slot[0]().zip_with(slot[1](), add[.int32]())
    for n in [384, 128]:
        var ys = List[Int32](length=n, fill=4)
        _ = ex.calibrate(zip, Dense(), source(xs), source(ys))
        var repeated = slot[0]().slice(0, n*2, 2).zip_with(slot[0]().slice(1, n*2, 2), add[.int32]())
        _ = ex.calibrate(repeated, Dense(), xs)
    var ys = List[Int32](length=256, fill=4)
    assert_true(not ex.explain(zip, Dense(), source(xs), source(ys)).scalar_cost)
    ex.tuning.interpolate = True
    var info = ex.explain(zip, Dense(), source(xs), source(ys))
    assert_equal(info.interpolation_bounds().value(), (128, 384))
    assert_equal(info.upload_bytes, 2 * 256 * 4)
    assert_equal(ex.run(zip, Dense(), source(xs), source(ys))[255], 6)
    var repeated = slot[0]().slice(0, 512, 2).zip_with(slot[0]().slice(1, 512, 2), add[.int32]())
    assert_true(ex.explain(repeated, Dense(), xs).estimate_source() == .interpolated)
    var changed = slot[0]().slice(0, 512, 2).zip_with(slot[0]().slice(2, 513, 2), add[.int32]())
    assert_true(not ex.explain(changed, Dense(), xs).scalar_cost)
    # Manual and timed samples need not use the same unit.
    ys.resize(384, 4)
    ex.tuning.record(ex.explain(zip, Dense(), source(xs), source(ys)), Costs(1, 2, 3, 0, 0, 0, 0))
    ys.resize(256, 4)
    assert_true(not ex.explain(zip, Dense(), source(xs), source(ys)).scalar_cost)


def triple(var x: Int32) -> Int32:
    return 3 * x


def difference(var x: Int32, var y: Int32) -> Int32:
    return x - y


def positive(var x: Int32) -> Bool:
    return x > 0


def check_custom() raises:
    from fp.arrays import stage
    from fp.functions import identity, flow
    var xs = List[Int32](length=129, fill=2)
    var ex = Executor()
    var scale = stage[triple, name="example.triple"]()
    var offset = stage[difference, name="example.subtract"](Int32(1))
    var combine = stage[difference, name="example.subtract"]()
    var job = slot().map(scale.copy()).map(offset.copy()).zip_with(slot(), combine.copy())
    assert_equal(ex.run(job, xs)[0], 3)
    assert_true(ex.calibrate(job, xs).calibrated)
    var equivalent = slot().map[identity[Int32]]().map(scale.copy()).map(offset.copy()).zip_with(
        slot().map(flow[Int32]()), combine.copy()
    )
    assert_true(ex.explain(equivalent, xs).calibrated)
    var other = slot().map(scale.copy()).map(offset.copy()).zip_with(
        slot(), stage[difference, name="example.alternate"]()
    )
    assert_true(not ex.explain(other, xs).calibrated)
    var test = stage[positive, name="example.positive"]()
    var query = slot().filter(test.copy()).map(scale.copy()).map(offset.copy()).filter(test.copy())
    assert_equal(ex.run(query, xs)[0], 5)
    ex.tuning.record(ex.explain(query, xs), Costs(1, 2, 3, 0, 0, 0, 0))
    assert_true(ex.explain(query, xs).calibrated)
    var unchanged = slot().filter(test.copy()).map(scale.copy()).map(offset.copy()).filter(
        test.copy()
    ).map[identity[Int32]]()
    assert_true(ex.explain(unchanged, xs).calibrated)
    var opaque = slot().filter(test.copy()).map[triple]().map(offset.copy()).filter(test.copy())
    assert_true(not ex.explain(opaque, xs).calibrated)
    var failed = False
    try:
        _ = ex.calibrate(opaque, xs)
    except e:
        failed = String(e) == "calibration requires an identifiable managed workload"
    assert_true(failed)


def check_membership() raises:
    from fp.arrays import Count, Above
    var xs = List[Int32](length=93, fill=2)
    var ex = Executor()
    var raw = slot().filter(Above(Int32(0))).count()
    var q = slot().filter(Above(Int32(0))).map[triple]()
    var amounts = Costs(1, 2, 3, 0, 0, 0, 0)
    ex.tuning.record(ex.explain(raw, xs), amounts)
    assert_true(ex.explain(q, Count(), xs).calibrated)
    assert_true(ex.explain(slot().filter(Above(Int32(0))).map[triple]().count(), xs).calibrated)
    assert_true(not ex.explain(q, xs).calibrated)
    var nested = slot().filter(Above(Int32(0))).map[triple]().filter(Above(Int32(5)))
    assert_true(not ex.explain(nested, Count(), xs).calibrated)
    assert_equal(ex.run(nested, Count(), xs), len(xs))
