"""Profiles are specific to the measured workload and cannot grant capability."""

from fp.arrays import Executor, Backend, EstimateSource, DenseCosts, slot, Dense, add, multiply
from std.testing import assert_equal, assert_true


def main() raises:
    check_interpolation()
    check_density()
    var ex = Executor()
    var xs = List[Int32](length=128, fill=1)
    var job = slot[0]().map(add(Int32(4)))
    var info = ex.explain(job, Dense(), xs)
    assert_true(not info.calibrated)
    assert_true(info.estimate_source() == EstimateSource.absent)
    assert_true(not info.interpolation_bounds())
    var rates = DenseCosts(5, 2, 0, 1, 2, 3, 4)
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
    ex.tuning.record(ex.explain(job, Dense(), xs), DenseCosts(8, 9, 0, 0, 0, 0, 0))
    assert_equal(ex.explain(job, Dense(), xs).scalar_cost.value(), 129.0 * 8)
    xs.resize(128, 0)
    rates.scalar = 1
    ex.tuning.record(info, rates)
    assert_true(ex.explain(job, Dense(), xs).decision.backend == Backend.scalar)
    xs.append(1)
    assert_equal(ex.explain(job, Dense(), xs).scalar_cost.value(), 129.0 * 8)
    xs.resize(128, 0)
    ex.costs = DenseCosts(5, 0, 1, 1, 1, 1, 1)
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
    var slow = DenseCosts(12, 4, 1, 1, 0, 4, 2)
    var fast = DenseCosts(4, 8, 3, 3, 0, 8, 6)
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
        ex.tuning.record(ex.explain(all, Compact(), source(xs)), DenseCosts(1, 2, 3, 0, 0, 0, 0))
    var xs = List[Int32](length=256, fill=1)
    assert_true(ex.explain(all, Compact(), source(xs)).scalar_cost)
    # The identical observed length of these two results is invisible to inspection.
    assert_true(not ex.explain(some, Compact(), source(xs)).scalar_cost)
    assert_equal(len(ex.run(some, Compact(), source(xs))), len(xs))
