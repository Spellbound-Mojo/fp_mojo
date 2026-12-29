"""Profiles are specific to the measured workload and cannot grant capability."""

from fp.arrays import Executor, Backend, DenseCosts, slot, Dense, add, multiply
from std.testing import assert_equal, assert_true


def main() raises:
    var ex = Executor()
    var xs = List[Int32](length=128, fill=1)
    var job = slot[0]().map(add(Int32(4)))
    var info = ex.explain(job, Dense(), xs)
    assert_true(not info.calibrated)
    var rates = DenseCosts(5, 2, 0, 1, 2, 3, 4)
    ex.tuning.record(info, rates, compilation=1000)
    ex.tuning.uses = 4
    var tuned = ex.explain(job, Dense(), xs)
    assert_true(tuned.calibrated and tuned.decision.backend == Backend.simd)
    assert_equal(tuned.preparation_cost, 250.0)
    assert_equal(tuned.movement_cost, 1536.0)
    assert_equal(tuned.device_cost.value(), 1793.0)
    assert_equal(ex.run(job, Dense(), xs)[100], 5)
    var other = slot[0]().map(multiply(Int32(4)))
    assert_true(not ex.explain(other, Dense(), xs).calibrated)
    xs.append(1)
    assert_true(not ex.explain(job, Dense(), xs).calibrated)
    xs.resize(128, 0)
    rates.scalar = 1
    ex.tuning.record(info, rates)
    assert_true(ex.explain(job, Dense(), xs).decision.backend == Backend.scalar)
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
