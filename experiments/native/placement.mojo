"""Compare completed native requests with the fastest eligible forced route."""

from std.testing import assert_equal
from std.builtin.rebind import downcast, rebind_var
from std.time import perf_counter_ns
from fp.algebra import SIMDSumMonoid
from fp.arrays import (
    Above, Backend, Compact, Count, Dense, DenseCosts, Execution, Exclusion, ParallelMonoid,
    Reduction, Report, convert, positive_quotient, slot, source,
)
from fp.arrays._execution import _Source


struct Sum(ParallelMonoid):
    # Each element is in [0, 7] and every partial sum fits in Int32.
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def inputs[d: DType = DType.int32](n: Int, step: Int) -> List[Scalar[d]]:
    var xs = List[Scalar[d]](length=n*step, fill=-1)
    for i in range(n):
        xs[i*step] = Scalar[d](i % 8)
    return xs^


@fieldwise_init
struct Timing(Copyable):
    var first: Int
    var warm: Float64


def weight[R: Movable & Deinitable](result: R) -> Int:
    comptime if R == Int:
        return rebind[Int](result)
    else:
        return len(rebind[downcast[R, Sized]](result))


@no_inline
def elapsed[
    E: Execution, R: Equatable & Writable & Movable & Deinitable, F: def(mut E) raises -> R,
](mut ex: E, run: F, expected: R, calls: Int) raises -> Timing:
    var begin = perf_counter_ns()
    var initial = run(ex)
    var first = perf_counter_ns() - begin
    assert_equal(initial, expected)
    var samples = List[Float64]()
    for _ in range(5):
        var total = 0
        var start = perf_counter_ns()
        for _ in range(calls):
            total += weight(run(ex))
        var end = perf_counter_ns()
        assert_equal(total, calls * weight(expected))
        samples.append(Float64(end - start) / Float64(calls))
    sort(samples)
    return Timing(first, samples[2])


def trial[
    E: Execution, I: def(E) raises -> Report, R: Equatable & Writable & Movable & Deinitable, F: def(mut E) raises -> R,
](
    mut auto: E, mut scalar: E, mut simd: E, mut gpu: E, inspect: I,
    run: F, expected: R, operation: String, dtype: DType, step: Int,
    threshold: Int, hits: Int, train: Bool, original: Bool,
) raises:
    var report = inspect(auto)
    var n = report.length
    var calls = max(4, min(32, 65536 // n))
    var a = elapsed(scalar, run, expected, calls)
    var b = a.copy()
    var c = a.copy()
    if report.simd == Exclusion.eligible:
        b = elapsed(simd, run, expected, calls)
    if report.device == Exclusion.eligible:
        c = elapsed(gpu, run, expected, calls)
    if train:
        # Rates include movement and waits. Price those only once.
        var size = Float64(n)
        auto._tuning().record(report, DenseCosts(a.warm/size, b.warm/size, c.warm/size, 0, 0, 0, 0))
    var best = min(a.warm, min(b.warm, c.warm))
    var packed = report.simd == Exclusion.eligible
    var device = report.device == Exclusion.eligible
    if not original:
        print("train" if train else "held", operation, dtype, n, step, threshold, hits,
              report.resident, a.first, b.first if packed else -1, c.first if device else -1,
              Int(a.warm), Int(b.warm) if packed else -1, Int(c.warm) if device else -1)
    if train:
        assert_equal(inspect(auto).calibrated, True)
        return

    def loss(info: Report) {imm a, imm b, imm c, imm best} -> Int:
        var chosen = info.decision.backend
        var picked = c.warm if chosen == Backend.device else b.warm if chosen == Backend.simd else a.warm
        return Int(picked - best)

    if original:
        assert_equal(report.calibrated, n == 4097 and step == 1 and not report.resident)
    else:
        print("default", loss(report))
        auto._tuning().interpolate = True
        report = inspect(auto)
        assert_equal(Bool(report.interpolation_bounds()), True)
    var chosen = report.decision.backend
    var actual = elapsed(auto, run, expected, calls)
    print("test" if original else "choice", n, step, threshold, hits, report.resident, report.calibrated,
          "gpu" if chosen == Backend.device else "simd" if chosen == Backend.simd else "scalar",
          Int(a.warm), Int(b.warm) if packed else -1, Int(c.warm) if device else -1,
          Int(actual.warm), loss(report))
    auto._tuning().interpolate = False


def selection[E: Execution, X: _Source](
    mut auto: E, mut scalar: E, mut simd: E, mut gpu: E, data: X,
    step: Int, threshold: Int, train: Bool, original: Bool,
) raises:
    comptime T = Scalar[X.D]
    var job = slot[0]().slice(0, len(data), step).select(Above(T(threshold)), positive_quotient(T(120)))
    var expected = List[T]()
    for i in range(len(data) // step):
        if i % 8 > threshold:
            expected.append(T(120 // (i % 8)))

    def inspect_compact(ex: E) raises {imm job, imm data} -> Report:
        return ex.explain(job, Compact(), data)

    def compact(mut ex: E) raises {imm job, imm data} -> List[T]:
        return ex.run(job, Compact(), data)

    trial(auto, scalar, simd, gpu, inspect_compact, compact, expected,
          "compact", X.D, step, threshold, len(expected), train, original)
    if not original:
        def inspect_count(ex: E) raises {imm job, imm data} -> Report:
            return ex.explain(job, Count(), data)

        def count(mut ex: E) raises {imm job, imm data} -> Int:
            return ex.run(job, Count(), data)

        trial(auto, scalar, simd, gpu, inspect_count, count, len(expected),
              "count", X.D, step, threshold, len(expected), train, original)


def compare[E: Execution, X: _Source](
    mut auto: E, mut scalar: E, mut simd: E, mut gpu: E, data: X, step: Int,
) raises:
    for threshold in [0, 6]:
        selection(auto, scalar, simd, gpu, data, step, threshold, False, True)


def staged[E: Execution](mut ex: E, mut scalar: E, mut simd: E, mut gpu: E) raises:
    var training = inputs(4097, 1)
    selection(ex, scalar, simd, gpu, source(training), 1, 3, True, True)
    for n in [257, 4097, 65537]:
        for step in [1, 3]:
            var xs = inputs(n, step)
            compare(ex, scalar, simd, gpu, source(xs), step)


def profile[E: Execution, X: _Source](
    mut auto: E, mut scalar: E, mut simd: E, mut gpu: E, data: X, step: Int, train: Bool,
) raises:
    var job = slot[0]().slice(0, len(data), step).map(convert[X.D, .int32]())
    var expected = List[Int32]()
    var total = 0
    for i in range(len(data) // step):
        expected.append(Int32(i % 8))
        total += i % 8

    def inspect_dense(ex: E) raises {imm job, imm data} -> Report:
        return ex.explain(job, Dense(), data)

    def dense(mut ex: E) raises {imm job, imm data} -> List[Int32]:
        var answer = ex.run(job, Dense(), data)
        comptime assert type_of(answer) == List[Int32]
        return rebind_var[List[Int32]](answer^)

    def inspect_reduce(ex: E) raises {imm job, imm data} -> Report:
        return ex.explain(job, Reduction[Sum](), data)

    def reduce(mut ex: E) raises {imm job, imm data} -> Int:
        return Int(ex.run(job, Reduction[Sum](), data))

    trial(auto, scalar, simd, gpu, inspect_dense, dense, expected,
          "dense", X.D, step, -1, len(expected), train, False)
    trial(auto, scalar, simd, gpu, inspect_reduce, reduce, total,
          "reduce", X.D, step, -1, 1, train, False)
    if train:
        selection(auto, scalar, simd, gpu, data, step, 3, True, False)
    else:
        for threshold in [0, 6]:
            selection(auto, scalar, simd, gpu, data, step, threshold, False, False)


def sweep[d: DType, F: def(List[Scalar[d]], Int, Bool) raises -> NoneType](visit: F) raises:
    # Each held length has a measured neighbour on either side.
    for n, train in [
        (129, True), (1025, True), (16385, True), (98305, True),
        (257, False), (4097, False), (65537, False),
    ]:
        for step in [1, 3]:
            var xs = inputs[d](n, step)
            visit(xs, step, train)
