"""The executor owns streaming buffers, while callers own host results."""

from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.arrays import Dense, slot, stage
from fp_gpu import Backend, Executor, source
from test_expression_host import offset_by


def add(var a: Int16, var b: Int32) -> Int32:
    return Int32(a) + b


def main() raises:
    var ctx = DeviceContext()
    var ex = Executor(ctx)
    var xs = List[Int16](length=1031, fill=9)
    var job = slot[0]().map(stage[offset_by](Int32(2)))
    var info = ex.explain(job, Dense(), xs)
    assert_true(not info.waits())
    var first = ex.run(job, Dense(), xs)
    assert_equal(len(ex._store.slots), 0)
    ex.force = Backend.device
    for n in [1, 1031, 33, 1031]:
        var values = List[Int16](length=n, fill=Int16(n))
        assert_true(ex.explain(job, Dense(), values).waits())
        var output = ex.run(job, Dense(), values)
        assert_equal(len(output), n)
        assert_equal(len(ex._store.slots), 2)
        for i in range(n):
            assert_equal(output[i], Int32(n + 2))
    assert_equal(first[0], Int32(11))
    assert_equal(len(ex._store.slots[0].device.value()), 2062)
    ex.finish()
    # Simulate the state left by an interrupted submission. No reuse is
    # permitted until the caller confirms completion.
    ex._store.pending = True
    var rejected = False
    try:
        _ = ex.run(job, Dense(), xs)
    except:
        rejected = True
    assert_true(rejected)
    ex.finish()
    assert_true(ex.explain(job, Dense(), xs).waits())

    var ys: List[Int32] = [1, 2, 3, 4]
    var mixed = slot[0]().zip_with(slot[2]().slice(0, 4, 2), stage[add]())
    var repeated = slot[0]().zip_with(mixed^, stage[add]())
    var mirror = ctx.enqueue_create_buffer[.int32](4)
    var pinned = ctx.enqueue_create_host_buffer[.int32](4)
    for i in range(4):
        pinned[i] = ys[i]
    ctx.enqueue_copy(mirror, pinned)
    var z = source(ys, mirror)
    var detail = ex.explain(repeated, Dense(), source(xs), source(ys), z)
    assert_equal(detail.upload_bytes, 4)
    assert_equal(detail.download_bytes, 8)
    assert_true(detail.resident)
    for backend in [Backend.scalar, Backend.device]:
        ex.force = backend
        var values = ex.run(repeated, Dense(), source(xs), source(ys), z)
        assert_equal(len(values), 2)
        assert_equal(values[0], 19)
        assert_equal(values[1], 21)
    rejected = False
    try:
        _ = ex.run(slot[0]().slice(0, 5), Dense(), ys)
    except:
        rejected = True
    assert_true(rejected and not ex._store.pending)

    var range_data: List[Int32] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    from fp.arrays import subtract
    var use_twice = slot[0]().slice(1, 11, 2).zip_with(
        slot[0]().slice(3, 12), subtract[.int32]()
    ).slice(1, 5, 2)
    # Reads [3, 7] and [4, 6]. One upload covers [3, 8).
    var before = ex._store.traffic.copy()
    assert_equal(ex.explain(use_twice, Dense(), range_data).upload_bytes, 20)
    var result = ex.run(use_twice, Dense(), range_data)
    assert_equal(ex._store.traffic.uploaded - before.uploaded, 20)
    assert_equal(ex._store.traffic.downloaded - before.downloaded, 8)
    assert_equal(result[0], -1)
    assert_equal(result[1], 1)

    from fp.arrays import DenseCosts, add as increase, Exclusion
    var measured = slot[0]().map(increase(Int32(1)))
    ex.force = None
    var current = ex.explain(measured, Dense(), ys)
    ex.tuning.record(current, DenseCosts(10, 10, 1, 0, 0, 1, 1), compilation=100)
    var cold = ex.explain(measured, Dense(), ys)
    assert_true(cold.decision.backend == Backend.scalar)
    var observed = ex._store.traffic.waits
    assert_equal(ex.run(measured, Dense(), ys)[0], 2)
    assert_equal(ex._store.traffic.waits, observed)
    ex.tuning.uses = 8
    var warm = ex.explain(measured, Dense(), ys)
    assert_true(warm.waits() and warm.calibrated)
    assert_equal(ex.run(measured, Dense(), ys)[0], 2)
    assert_equal(ex._store.traffic.waits, observed + 1)
    var forked = slot[0]().fork[True](increase(Int32(3)), subtract(Int32(4)))
    ex.tuning.scratch_limit = 1
    ex.force = Backend.device
    var blocked = ex.explain(forked, Dense(), source(ys))
    assert_true(blocked.device == Exclusion.storage and blocked.decision.backend == Backend.unavailable)
