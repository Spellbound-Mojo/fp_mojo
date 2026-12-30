"""Measure completed host results and repeated reuse of current device inputs."""

from max.gpu.host import DeviceContext
from std.sys.info import size_of
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from fp.arrays import Above, Compact, Count, Dense, slot, positive_quotient
from fp_gpu import Backend, DenseCosts, Executor, source


def check[dtype: DType](ctx: DeviceContext[]) raises:
    comptime T = Scalar[dtype]
    var ex = Executor(ctx)
    var dense = slot[0]().map(positive_quotient(T(120)))
    var selected = slot[0]().select(Above[dtype](0), positive_quotient(T(120)))
    for n in [257, 8193, 65537]:
        var xs = List[T](length=n, fill=0)
        var hits = 0
        for i in range(n):
            xs[i] = T(i % 15 - 7)
            hits += Int(xs[i] > 0)
        var mirror = ex.upload(xs)
        ex.finish()
        var rates = DenseCosts(0, 0, 0, 0, 0, 0, 0)
        for mode in range(4):
            ex.force = Backend.scalar if not mode else Backend.simd if mode == 1 else Backend.device
            var data = source(xs, mirror) if mode == 3 else source(xs)
            var plan = ex.explain(dense, Dense(), data)
            assert_true(plan.decision.backend == ex.force.value())
            assert_equal(plan.upload_bytes, 0 if mode == 3 else n * size_of[T]())
            var before = ex._store.traffic.copy()
            var output = ex.run(dense, Dense(), data)
            var count = ex.run(selected, Count(), data)
            var kept = ex.run(selected, Compact(), data)
            var warm = ex._store.traffic.copy()
            print("warm", dtype, n, mode, warm.allocations - before.allocations,
                  warm.pinned - before.pinned, warm.uploaded - before.uploaded,
                  warm.downloaded - before.downloaded, warm.waits - before.waits)
            var elapsed: Float64 = 0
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
                    if repeats == 8:
                        elapsed += Float64(middle - start)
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
            var after = ex._store.traffic.copy()
            # 3 samples of 1 + 8 completed calls for each of the three
            # requests. The mirror snapshot is outside both timing groups.
            comptime groups = 3 * (1 + 8)
            assert_equal(after.allocations, warm.allocations)
            assert_equal(after.pinned, warm.pinned)
            assert_equal(after.uploaded - warm.uploaded, groups * 3 * plan.upload_bytes if mode == 2 else 0)
            var downloads = plan.download_bytes + 2 * size_of[Int64]() + hits * size_of[T]()
            assert_equal(after.downloaded - warm.downloaded, groups * downloads if mode >= 2 else 0)
            assert_equal(after.waits - warm.waits, groups * 4 if mode >= 2 else 0)

            # Fit an end-to-end rate only at this measured size and residency.
            # Time already includes movement and waits. Do not charge twice.
            var rate = elapsed / Float64(24 * n)
            if not mode:
                rates.scalar = rate
            elif mode == 1:
                rates.simd = rate
            else:
                rates.device = rate
                ex.force = None
                ex.tuning.record(plan, rates)
                var chosen = ex.explain(dense, Dense(), data)
                assert_true(chosen.calibrated)
                var gpu = rate < min(rates.scalar, rates.simd)
                assert_equal(chosen.waits(), gpu)
                output = ex.run(dense, Dense(), data)
                assert_equal(output[8], 120)
                assert_equal(ex._store.traffic.waits - after.waits, Int(gpu))
                print("selected", dtype, n, mode, "device" if gpu else
                      "simd" if chosen.decision.backend == Backend.simd else "scalar")


def main() raises:
    var ctx = DeviceContext()
    check[.int16](ctx)
    check[.int32](ctx)
