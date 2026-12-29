"""Measure completed host results and repeated reuse of current device inputs."""

from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from fp.arrays import Above, Compact, Count, Dense, slot, stage
from fp_gpu import Backend, Executor, source
from guarded import operation


def projected[dtype: DType](var x: Scalar[dtype]) -> Scalar[dtype]:
    return operation(Scalar[dtype](120))(x)


def check[dtype: DType](ctx: DeviceContext[]) raises:
    comptime T = Scalar[dtype]
    var ex = Executor(ctx)
    var dense = slot[0]().map(stage[projected[dtype]]())
    var selected = slot[0]().select(Above[dtype](0), stage[projected[dtype]]())
    for n in [257, 8193, 65537]:
        var xs = List[T](length=n, fill=0)
        var hits = 0
        for i in range(n):
            xs[i] = T(i % 15 - 7)
            hits += Int(xs[i] > 0)
        var mirror = ex.upload(xs)
        ex.finish()
        for mode in range(4):
            ex.force = Backend.scalar if not mode else Backend.simd if mode == 1 else Backend.device
            var data = source(xs, mirror) if mode == 3 else source(xs)
            var plan = ex.explain(dense, Dense(), data)
            assert_true(plan.decision.backend == ex.force.value())
            assert_equal(plan.upload_bytes, 0 if mode == 3 else n * (2 if dtype == DType.int16 else 4))
            var output = ex.run(dense, Dense(), data)
            var count = ex.run(selected, Count(), data)
            var kept = ex.run(selected, Compact(), data)
            for repeats in [1, 8]:
                for _ in range(3):
                    var start = perf_counter_ns()
                    for _ in range(repeats):
                        output = ex.run(dense, Dense(), data)
                    var middle = perf_counter_ns()
                    for _ in range(repeats):
                        count = ex.run(selected, Count(), data)
                    var last = perf_counter_ns()
                    for _ in range(repeats):
                        kept = ex.run(selected, Compact(), data)
                    var end = perf_counter_ns()
                    print("managed", dtype, n, mode, repeats, (middle-start)//repeats,
                          (last-middle)//repeats, (end-last)//repeats)
                    assert_equal(count, hits)
                    assert_equal(len(kept), hits)
                    var pos = 0
                    for i in range(n):
                        var x = Int(xs[i])
                        var expected = T(120 // x if x > 0 else 0)
                        assert_equal(output[i], expected)
                        if x > 0:
                            assert_equal(kept[pos], expected)
                            pos += 1


def main() raises:
    var ctx = DeviceContext()
    check[.int16](ctx)
    check[.int32](ctx)
