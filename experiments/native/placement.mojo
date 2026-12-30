"""Compare native placement on new requests with warmed forced executions."""

from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from fp.arrays import (
    Above, Backend, Compact, DenseCosts, Execution, Exclusion, positive_quotient, slot, source,
)
from fp.arrays._execution import _Source
from fp.arrays._plan import _Node, _Query
from fp.callables import Unary


def inputs(n: Int, step: Int) -> List[Int32]:
    var xs = List[Int32](length=n*step, fill=-1)
    for i in range(n):
        xs[i*step] = Int32(i % 8)
    return xs^


@no_inline
def elapsed[E: Execution, N: _Node, P: Unary & Copyable, F: Unary & Copyable, X: _Source](
    mut ex: E, job: _Query[N, P, F], data: X, expected: List[Int32], calls: Int,
) raises -> Float64:
    var warm = ex.run(job, Compact(), data)
    comptime assert type_of(warm) == List[Int32]
    assert_equal(rebind[List[Int32]](warm), expected)
    var samples = List[Float64]()
    for _ in range(5):
        var total = 0
        var start = perf_counter_ns()
        for _ in range(calls):
            total += len(ex.run(job, Compact(), data))
        var end = perf_counter_ns()
        assert_equal(total, calls * len(expected))
        samples.append(Float64(end - start) / Float64(calls))
    sort(samples)
    return samples[2]


def trial[E: Execution, X: _Source](
    mut auto: E, mut scalar: E, mut simd: E, mut gpu: E, data: X,
    step: Int, threshold: Int32, *, train: Bool = False,
) raises:
    var job = slot[0]().slice(0, len(data), step).select(
        Above(threshold), positive_quotient(Int32(120))
    )
    var report = auto.explain(job, Compact(), data)
    var n = report.length
    var expected = List[Int32]()
    for i in range(n):
        if Int32(i % 8) > threshold:
            expected.append(Int32(120 // (i % 8)))
    # Timings include staging, scratch reuse, live-prefix copies and
    # completion. Never add movement a second time when recording rates.
    var calls = max(4, min(32, 65536 // n))
    var a = elapsed(scalar, job, data, expected, calls)
    var b = a
    var c = a
    if report.simd == Exclusion.eligible:
        b = elapsed(simd, job, data, expected, calls)
    if report.device == Exclusion.eligible:
        c = elapsed(gpu, job, data, expected, calls)
    if train:
        var size = Float64(n)
        auto._tuning().record(report, DenseCosts(a/size, b/size, c/size, 0, 0, 0, 0))
        assert_true(auto.explain(job, Compact(), data).calibrated)
        return
    # Data distribution and threshold are deliberately absent from the key.
    assert_equal(report.calibrated, n == 4097 and step == 1 and not report.resident)
    var chosen = report.decision.backend
    var picked = c if chosen == Backend.device else b if chosen == Backend.simd else a
    var actual = elapsed(auto, job, data, expected, calls)
    var best = min(a, min(b, c))
    print("test", n, step, threshold, len(expected), report.resident, report.calibrated,
          "gpu" if chosen == Backend.device else "simd" if chosen == Backend.simd else "scalar",
          Int(a), Int(b) if report.simd == Exclusion.eligible else -1,
          Int(c) if report.device == Exclusion.eligible else -1, Int(actual), Int(picked-best))


def compare[E: Execution, X: _Source](
    mut auto: E, mut scalar: E, mut simd: E, mut gpu: E, data: X, step: Int,
) raises:
    for threshold in [Int32(0), Int32(6)]:
        trial(auto, scalar, simd, gpu, data, step, threshold)


def staged[E: Execution](mut ex: E, mut scalar: E, mut simd: E, mut gpu: E) raises:
    var training = inputs(4097, 1)
    trial(ex, scalar, simd, gpu, source(training), 1, 3, train=True)
    for n in [257, 4097, 65537]:
        for step in [1, 3]:
            var xs = inputs(n, step)
            compare(ex, scalar, simd, gpu, source(xs), step)
