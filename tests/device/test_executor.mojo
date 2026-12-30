"""The executor owns streaming buffers, while callers own host results."""

from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.arrays import Dense, slot, stage, Above, Compact, Exclusion, add as increase
from fp_gpu import Backend, Executor, source
from test_expression_host import evaluate, offset_by, HostOffset


def add(var a: Int16, var b: Int32) -> Int32:
    return Int32(a) + b


def increment(var x: Int32) -> Int32:
    return x + 1


def check_host_capture(mut ex: Executor) raises:
    var xs: List[Int16] = [1, 2, 3]
    var offset = HostOffset([Int32(4)])
    var job = slot[0]().slice(1, 3).map(offset.copy())
    var report = ex.explain(job, Dense(), xs)
    assert_true(report.device == Exclusion.layout)
    assert_true(report.decision.backend == Backend.scalar)
    assert_equal(ex.run(job, Dense(), xs)[1], 7)
    var q = slot[0]().select(Above(Int16(1)), offset.copy())
    assert_equal(ex.run(q, Compact(), source(xs))[0], 6)
    var branches = slot[0]().fork(offset.copy(), offset.copy())
    var (a, b) = evaluate(ex, branches, source(xs))
    assert_equal(a[1] + b[2], 13)
    ex.force = Backend.device
    assert_true(ex.explain(job, Dense(), xs).decision.backend == Backend.unavailable)
    var rejected = False
    try:
        _ = ex.run(job, Dense(), xs)
    except:
        rejected = True
    assert_true(rejected)
    assert_equal(len(ex._store.slots), 0)
    assert_equal(ex._store.traffic.uploaded + ex._store.traffic.downloaded + ex._store.traffic.waits, 0)
    ex.force = None


def main() raises:
    var ctx = DeviceContext()
    check_reuse(ctx)
    check_selection(ctx)
    check_membership(ctx)
    var ex = Executor(ctx)
    check_host_capture(ex)
    var xs = List[Int16](length=1031, fill=9)
    var job = slot().map[offset_by](Int32(2))
    var info = ex.explain(job, Dense(), xs)
    assert_true(not info.waits())
    var first = ex.run(job, Dense(), xs)
    # Both spellings must expose the concrete result of a stage imported
    # from another module, including through the precompiled GPU adapter.
    assert_equal(ex.run(job, Dense(), source(xs))[0], Int32(11))
    assert_equal(len(ex._store.slots), 0)
    ex.force = Backend.device
    for n in [1, 1031, 33, 1031]:
        var values = List[Int16](length=n, fill=Int16(n))
        assert_true(ex.explain(job, Dense(), values).waits())
        var output = ex.run(job, values)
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
    var mixed = slot[0]().zip_with(slot[2]().slice(0, 4, 2), stage[add, name="example.mixed_add"]())
    var repeated = slot().zip_with[add](mixed^)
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

    from fp.arrays import Costs
    var measured = slot[0]().map(stage[increment, name="example.increment"]())
    ex.force = None
    var current = ex.explain(measured, Dense(), ys)
    ex.tuning.record(current, Costs(10, 10, 1, 0, 0, 1, 1), compilation=100)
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


def check_reuse(ctx: DeviceContext[]) raises:
    var ex = Executor(ctx, force=Backend.device)
    var xs = List[Int32](length=1031, fill=10)
    var old = ex.upload(xs)
    ex.finish()
    var initial = ex.run(slot[0]().map(increase(Int32(2))), Dense(), source(xs))
    var warm = ex._store.traffic.copy()
    xs[0] = -9
    # The old mirror is no longer current. Omit it, then supply a new
    # snapshot explicitly. Neither input storage nor captures are cached.
    var next = ex.run(slot[0]().map(increase(Int32(5))), Dense(), source(xs))
    assert_equal(next[0], -4)
    assert_equal(initial[0], 12)
    var short: List[Int32] = [3, 4]
    var invalid = False
    try:
        _ = source(short, old)
    except:
        invalid = True
    assert_true(invalid)
    var small = ex.run(slot[0]().map(increase(Int32(1))), Dense(), source(short))
    assert_equal(len(small), 2)
    assert_equal(small[1], 5)
    assert_equal(ex._store.traffic.allocations, warm.allocations)
    assert_equal(ex._store.traffic.pinned, warm.pinned)
    assert_equal(ex._store.traffic.uploaded - warm.uploaded, 4*(len(xs)+len(short)))
    var current = ex.upload(xs)
    ex.finish()
    var sent = ex._store.traffic.uploaded
    assert_equal(ex.run(slot[0]().map(increase(Int32(7))), Dense(), source(xs, current))[0], -2)
    assert_equal(ex._store.traffic.uploaded, sent)


def check_selection(ctx: DeviceContext[]) raises:
    from fp.arrays import Count, square_root

    var ex = Executor(ctx, force=Backend.device)
    var xs = List[Float32](length=67, fill=-1)
    xs[0] = 9
    xs[66] = 4
    var positive = slot().filter(Above(Float32(0))).map(square_root[.float32]())
    var expected: List[Float32] = [3, 2]
    assert_equal(ex.run(positive, Count(), Span(xs)), 2)
    assert_equal(ex.run(positive, xs), expected)
    var mirror = ex.upload(xs)
    ex.finish()
    var uploaded = ex._store.traffic.uploaded
    assert_equal(ex.run(positive, source(Span(xs), mirror)), expected)
    assert_equal(ex._store.traffic.uploaded, uploaded)
    var wide: List[Int64] = [Int64.min, 0, Int64.max]
    var selected = ex.run(slot().filter(Above(Int64(0))), wide)
    assert_equal(len(selected), 1)
    assert_equal(selected[0], Int64.max)


def check_membership(ctx: DeviceContext[]) raises:
    from fp.arrays import Count
    from fp_gpu import resident
    var ex = Executor(ctx, force=Backend.device)
    var xs: List[Int16] = [1, 2, 3]
    var q = slot().filter(Above(Int16(1))).map(HostOffset([Int32(4)]))
    assert_true(ex.explain(q, xs).decision.backend == Backend.unavailable)
    assert_true(ex.explain(q, Count(), xs).decision.backend == Backend.device)
    assert_equal(ex.run(q, Count(), xs), 2)
    var input = ex.upload(xs)
    var before = ex._store.traffic.waits
    var counted = ex.submit(q^.count(), resident(input))
    assert_equal(ex._store.traffic.waits, before)
    assert_equal(ex.read(counted), 2)
    var nested = slot().filter(Above(Int16(1))).map(HostOffset([Int32(4)])).filter(Above(Int32(6)))
    assert_true(ex.explain(nested, Count(), xs).decision.backend == Backend.unavailable)
    ex.force = Backend.scalar
    assert_equal(ex.run(nested, Count(), xs), 1)
