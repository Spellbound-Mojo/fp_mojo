"""Use one program for completed host and GPU results."""

from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.arrays import Dense, slot, stage
from fp_gpu import Backend, Costs, DenseCosts, execute, explain
from test_expression_host import offset_by, HostOffset


def main() raises:
    var ctx = DeviceContext()
    comptime n = 1031
    var source = ctx.enqueue_create_host_buffer[.int16](n)
    var result = ctx.enqueue_create_host_buffer[.int32](n)
    var x = ctx.enqueue_create_buffer[.int16](n)
    var y = ctx.enqueue_create_buffer[.int32](n)
    for i in range(n):
        source.as_span()[i] = Int16(i)
    var job = slot[0]().map(stage[offset_by](Int32(7)))
    var rates = Costs(8, 4, 1, 0.1, 0.1, 20, 10)
    result.as_span()[0] = -91
    var denied = explain(ctx, job, Dense(), source, result, x, y, force=Optional(Backend.device))
    assert_true(denied.device == .transfer and denied.decision.backend == .unavailable)
    assert_true(not denied.waits() and not denied.device_cost)
    var info = explain(ctx, job, Dense(), source, result, x, y,
        allow_transfer=True, allow_wait=True, costs=Optional(rates.copy()))
    assert_true(info.waits() and info.device == .eligible)
    assert_equal(info.upload_bytes, 2*n)
    assert_equal(info.download_bytes, 4*n)
    assert_equal(info.scratch_bytes, 0)
    assert_equal(info.simd_cost.value(), Float64(n)*4)
    assert_equal(result.as_span()[0], Int32(-91))
    var selected = execute(ctx, job, Dense(), source, result, x, y,
        allow_transfer=True, allow_wait=True, costs=Optional(rates.copy()))
    assert_true(info.decision.backend == selected.backend and selected.backend == .device)
    for i in range(n):
        assert_equal(result.as_span()[i], Int32(i + 7))
    assert_true(selected.reason == .estimates)
    # Only the already resident input makes the second GPU choice cheap.
    rates.upload = 8
    var local = execute(ctx, job, Dense(), source, result, x, y,
        allow_transfer=True, allow_wait=True, costs=Optional(rates.copy()))
    assert_true(local.backend == .simd)
    var again = execute(ctx, job, Dense(), source, result, x, y, resident=True,
        allow_transfer=True, allow_wait=True, costs=Optional(rates.copy()))
    assert_true(again.backend == .device)
    rates.upload = 0
    rates.scalar = 2
    for permitted in [True, False]:
        var safe = execute(ctx, job, Dense(), source, result, x, y,
            allow_transfer=permitted, allow_wait=not permitted, costs=Optional(rates.copy()))
        assert_true(safe.backend == .scalar and safe.reason == .capability)
    var uncalibrated = execute(ctx, job, Dense(), source, result, x, y,
        allow_transfer=True, allow_wait=True)
    assert_true(uncalibrated.backend != .device and uncalibrated.reason == .residence)
    for choice in [Backend.scalar, Backend.simd, Backend.device]:
        for i in range(n):
            result.as_span()[i] = -1
        var forced = execute(ctx, job, Dense(), source, result, x, y,
            allow_transfer=True, allow_wait=True, force=Optional(choice))
        assert_true(forced.backend == choice and forced.reason == .override)
        for i in range(n):
            assert_equal(result.as_span()[i], Int32(i + 7))
    var bad = ctx.enqueue_create_buffer[.int32](n - 1)
    var fallback = execute(ctx, job, Dense(), source, result, x, bad,
        allow_transfer=True, allow_wait=True, costs=Optional(rates.copy()))
    assert_true(fallback.backend == .scalar)
    for i in range(3):
        result.as_span()[0] = -7
        var rejected = False
        try:
            if i == 0:
                _ = execute(ctx, job, Dense(), source, result, x, y, force=Optional(Backend.device))
            elif i == 1:
                _ = execute(ctx, job, Dense(), source, result, x, bad,
                    allow_transfer=True, allow_wait=True, force=Optional(Backend.device))
            else:
                rates.simd = -1
                _ = execute(ctx, job, Dense(), source, result, x, y, costs=Optional(rates.copy()))
        except:
            rejected = True
        assert_true(rejected)
        assert_equal(result.as_span()[0], Int32(-7))
    var singleton = slot[0]().slice(0, 1, Int.max).map(stage[offset_by](Int32(7)))
    var one = ctx.enqueue_create_host_buffer[.int32](1)
    var temp = ctx.enqueue_create_buffer[.int32](1)
    var chosen = execute(ctx, singleton, Dense(), source, one, x, temp,
        allow_transfer=True, allow_wait=True, costs=Optional(DenseCosts(3, 2, 1, 0, 0, 0, 0)))
    assert_true(chosen.backend == .scalar and chosen.reason == .capability)
    assert_equal(one.as_span()[0], Int32(7))

    var only_host = slot[0]().map(HostOffset([Int32(11)]))
    var route = execute(ctx, only_host, Dense(), source, result, x, y,
                        allow_transfer=True, allow_wait=True, costs=Optional(DenseCosts(3, 2, 1, 0, 0, 0, 0)))
    assert_true(route.backend == .scalar or route.backend == .simd)
    assert_equal(result.as_span()[0], Int32(source.as_span()[0]) + 11)
