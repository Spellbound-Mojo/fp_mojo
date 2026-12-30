"""Named stages retain element type, guard safety, operand order and tails."""

from std.testing import assert_equal, assert_true
from fp.arrays import (
    slot, add, subtract, multiply, convert, absolute, square, square_root,
    Count, Compact, Above, AtLeast, stage, positive_quotient, source, Dense, Executor, Execution, Backend,
)


def check_math[E: Execution](mut executor: E) raises:
    var xs = List[Int16](length=1031, fill=2)
    xs[0] = Int16.min
    xs[1] = 0
    var ys = List[Int32](length=1030, fill=3)
    var job = slot[0]().map(convert[.int16, .int32]()).map(add(Int32(1))).map(
        multiply(Int32(2))
    ).zip_with(slot[1](), subtract[.int32]()).map(positive_quotient(Int32(60)))
    var result: List[Int32] = executor.run(job, Dense(), source(xs), source(ys))
    assert_equal(len(result), len(ys))
    assert_equal(result[0], 0)
    assert_equal(result[1], 0)
    assert_equal(result[1029], 20)
    var fs = List[Float32](length=1031, fill=-3)
    var roots = slot[0]().map(absolute[.float32]()).map(square[.float32]()).map(square_root[.float32]())
    assert_equal(executor.run(roots, Dense(), fs)[1030], 3.0)


def opaque(var x: Int32, var amount: Int32) -> Int32:
    return x ^ amount


def check_proof() raises:
    var ex = Executor()
    var xs: List[Int32] = [Int32.min, 0, 1, 2, Int32.max]
    for numerator in [Int32.min, Int32(-7), Int32(0), Int32(60), Int32(61), Int32.max]:
        var q = slot[0]().map(positive_quotient(numerator)).select(Above(Int32(60)), add(Int32(0)))
        var info = ex.explain(q, Count(), source(xs))
        assert_equal(Bool(info.known_count), numerator <= 60)
        if numerator <= 60:
            assert_equal(info.known_count.value(), 0)
            assert_equal(info.upload_bytes + info.download_bytes + info.scratch_bytes, 0)
        var hits = ex.run(q, Count(), source(xs))
        var out = ex.run(q, Compact(), source(xs))
        assert_equal(hits, Int(numerator > 60) + Int(numerator // 2 > 60))
        assert_equal(len(out), hits)
        if hits:
            assert_equal(out[0], numerator)
    var keep = slot[0]().map(positive_quotient(Int32(60))).select(AtLeast(Int32(60)), add(Int32(0)))
    assert_equal(ex.run(keep, Count(), source(xs)), 1)
    var empty = List[Int32]()
    assert_equal(ex.run(keep, Count(), source(empty)), 0)
    var universal = slot[0]().map(positive_quotient(Int32.min)).select(AtLeast(Int32.min), add(Int32(0)))
    assert_equal(ex.run(universal, Count(), source(xs)), len(xs))
    var full = ex.explain(universal, Compact(), source(xs))
    assert_true(not full.known_count)
    assert_equal(full.proven_count().value(), len(xs))
    assert_true(full.download_bytes > 0)
    var written = ex.run(universal, Compact(), source(xs))
    assert_equal(written[2], Int32.min)
    assert_equal(written[3], Int32.min // 2)
    var unknown = slot[0]().map(stage[opaque](Int32(60))).select(Above(Int32(60)), add(Int32(0)))
    assert_true(not ex.explain(unknown, Count(), source(xs)).known_count)
    assert_true(not ex.explain(unknown, Compact(), source(xs)).proven_count())
    # Both stages capture one scalar. Only the named operation has a proof
    # and a stable calibration identity.
    from fp.arrays import DenseCosts
    var named = slot[0]().map(positive_quotient(Int32(60)))
    ex.tuning.record(ex.explain(named, Dense(), xs), DenseCosts(1, 2, 3, 0, 0, 0, 0))
    assert_true(ex.explain(named, Dense(), xs).calibrated)
    var opaque_job = slot[0]().map(stage[opaque](Int32(60)))
    assert_true(not ex.explain(opaque_job, Dense(), xs).calibrated)
    var bad = slot[0]().slice(0, len(xs)+1).map(positive_quotient(Int32(60))).select(
        Above(Int32(60)), add(Int32(0))
    )
    var failed = False
    try:
        _ = ex.run(bad, Count(), source(xs))
    except:
        failed = True
    assert_true(failed)


def main() raises:
    check_proof()
    for backend in [Backend.scalar, Backend.simd]:
        var ex = Executor(force=backend)
        check_math(ex)
