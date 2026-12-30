"""Measure completed transfers, resident work and a round trip independently."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal
from std.time import perf_counter_ns
from fp.arrays import Dense, Expression
from fp_gpu import enqueue, resident
from guarded import Chain, chain
from cases import sample, expected


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("placement timing requires an accelerator")
    comptime n = 65537
    comptime repeats = 32
    var h = ctx.enqueue_create_host_buffer[.int32](n)
    var result = ctx.enqueue_create_host_buffer[.int64](n)
    var x = ctx.enqueue_create_buffer[.int32](n)
    var y = ctx.enqueue_create_buffer[.int64](n)
    var values = TileTensor(h, row_major(n))
    for i in range(n):
        values[i] = Int32(sample(i))
    var source = TileTensor(x, row_major(n)).as_imm()
    var output = TileTensor(y, row_major(n))
    var mapped = resident(source).map[SIMD[.int32, 2], Chain[.int32, .int64], chain[.int32, .int64]](
        SIMD[.int32, 2](24, -7)
    )
    var job = Expression(mapped^)
    ctx.enqueue_copy(x, h)
    enqueue(ctx, job, Dense(), output)
    ctx.synchronize()
    # These are independent wall-clock intervals. Submission can overlap
    # execution. A wait after a submission measures the remaining work.
    for _ in range(3):
        var start = perf_counter_ns()
        for _ in range(repeats):
            ctx.enqueue_copy(x, h)
            ctx.synchronize()
        var uploaded = perf_counter_ns()
        for _ in range(repeats):
            enqueue(ctx, job, Dense(), output)
        var submitted = perf_counter_ns()
        ctx.synchronize()
        var completed = perf_counter_ns()
        for _ in range(repeats):
            ctx.enqueue_copy(result, y)
            ctx.synchronize()
        var downloaded = perf_counter_ns()
        for _ in range(repeats):
            ctx.synchronize()
        var idle = perf_counter_ns()
        for _ in range(repeats):
            ctx.enqueue_copy(x, h)
            enqueue(ctx, job, Dense(), output)
            ctx.enqueue_copy(result, y)
            ctx.synchronize()
        var end = perf_counter_ns()
        print("ns: upload, submit, drain, resident, download, idle wait, round trip")
        print((uploaded-start)/repeats, (submitted-uploaded)/repeats,
              (completed-submitted)/repeats, (completed-uploaded)/repeats,
              (downloaded-completed)/repeats, (idle-downloaded)/repeats, (end-idle)/repeats)
    var returned = TileTensor(result, row_major(n))
    for i in range(n):
        assert_equal(returned[i], Int64(expected(24, i)-7))
