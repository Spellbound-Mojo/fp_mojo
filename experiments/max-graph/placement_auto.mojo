"""Compare completed, explicitly forced routes on one reusable plan."""

from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from fp.arrays import Dense, slot, stage
from fp_gpu import Backend, execute
from cases import sample, expected
from guarded import chain


def project(var x: Int32, var numerator: Int32) -> Int64:
    return chain[.int32, .int64](SIMD[.int32, 2](numerator, -7)).call(x)


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("placement calibration needs an accelerator")
    var job = slot[0]().map(stage[project](Int32(24)))
    comptime repeats = 32
    for n in [257, 65537]:
        var source = ctx.enqueue_create_host_buffer[.int32](n)
        var output = ctx.enqueue_create_host_buffer[.int64](n)
        var staged = ctx.enqueue_create_buffer[.int32](n)
        var destination = ctx.enqueue_create_buffer[.int64](n)
        for i in range(n):
            source.as_span()[i] = Int32(sample(i))
        ctx.synchronize()
        for route in [Backend.scalar, Backend.simd, Backend.device]:
            var warmup = execute(ctx, job, Dense(), source, output, staged, destination,
                allow_transfer=True, allow_wait=True, force=Optional(route))
            assert_true(warmup.backend == route)
        print("items", n, "ns through host result, scalar SIMD device")
        for _ in range(3):
            for route in [Backend.scalar, Backend.simd, Backend.device]:
                var start = perf_counter_ns()
                for _ in range(repeats):
                    _ = execute(ctx, job, Dense(), source, output, staged, destination,
                        allow_transfer=True, allow_wait=True, force=Optional(route))
                var elapsed = perf_counter_ns() - start
                print(elapsed / repeats, end=" ")
                for i in range(n):
                    assert_equal(output.as_span()[i], Int64(expected(24, i) - 7))
            print()
