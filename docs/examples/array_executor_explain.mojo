"""Inspect array job execution with `Executor`, `Report`, explicit requests, and `run_into`."""
from std.testing import assert_equal, assert_true
from fp.algebra import SIMDSumMonoid
from fp.arrays import (
    Above,
    Backend,
    Count,
    Exclusion,
    Executor,
    ParallelMonoid,
    Reduction,
    indexed,
    stage,
)
from fp.functions import flow


struct Sum(ParallelMonoid):
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def scale_add(var x: Int32, var bias: Int32) -> Int32:
    return x * 2 + bias


def square(var x: Int32) -> Int32:
    return x * x


def main() raises:
    var xs = List[Int32](length=16, fill=0)
    for i in range(16):
        xs[i] = Int32(i - 4)  # -4, -3, ..., 11

    # 1. Compose static stages with a copied scalar parameter.
    var transform = flow(stage[scale_add](Int32(1)), stage[square]())
    var dense = indexed().map(transform^)

    # Inspect the plan without running stages.
    var ex = Executor()
    var dense_report = ex.explain(dense, xs)
    assert_equal(dense_report.length, 16)
    assert_true(dense_report.simd == Exclusion.eligible)
    var count_report = ex.explain(dense, Count(), xs)
    assert_equal(count_report.known_count.value(), 16)

    # Force scalar vs. SIMD backends on the same reusable plan.
    ex.force = Backend.scalar
    var scalar_out = ex.run(dense, xs)
    ex.force = Backend.simd
    var simd_out = ex.run(dense, xs)
    ex.force = None
    assert_equal(scalar_out, simd_out)

    # Reuse `dense` for an explicit reduction without rebuilding the plan.
    var total = ex.run(dense, Reduction[Sum](), xs)
    assert_equal(total, 2384)

    # 2. Guarded compaction into preallocated storage, keeping untouched tail slots.
    var positive = indexed().filter(Above(Int32(0))).map[scale_add](Int32(10))
    var matches = ex.run(positive, Count(), xs)
    var buffer = List[Int32](length=len(xs), fill=-1)
    var written = positive.run_into(buffer, xs)
    assert_equal(written, matches)
    assert_equal(written, 11)
    assert_equal(buffer[0], 12)   # 1 * 2 + 10
    assert_equal(buffer[10], 32)  # 11 * 2 + 10
    assert_equal(buffer[11], -1)  # tail beyond `written` stays untouched

    print("dense length:", dense_report.length, "known count:", count_report.known_count.value())
    print("sum:", total, "first:", simd_out[0], "last:", simd_out[15])
    print("written:", written, "head:", buffer[0], "tail sentinel:", buffer[11])
