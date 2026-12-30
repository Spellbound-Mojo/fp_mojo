"""Measure inspection separately from end-to-end native execution."""

from std.time import perf_counter_ns
from std.testing import assert_equal
from fp.arrays import source, Execution, Dense, Report, slot, add
from fp.arrays._execution import _Source, _Inputs
from fp.arrays._plan import Plan, _Node


@no_inline
def inspect[E: Execution, N: _Node, X: _Source](ex: E, job: Plan[N], data: X) raises -> Report:
    return ex.explain(job, Dense(), data)


@no_inline
def complete[E: Execution, N: _Node, X: _Source](
    mut ex: E, job: Plan[N], data: X,
) raises -> List[Scalar[_Inputs[X].Result[N]]]:
    return ex.run(job, Dense(), data)


def repeated[E: Execution, X: _Source](mut ex: E, data: X, first: Int32, offset: Int32) raises:
    var job = slot[0]().map(add(offset))
    var warm = complete(ex, job, data)
    var n = len(data)
    assert_equal(len(warm), n)
    assert_equal(Int32(warm[0]), first + offset)
    var samples = max(8, min(512, 262144 // n))
    for _ in range(5):
        var lengths = 0
        var checksum: Int64 = 0
        var begin = perf_counter_ns()
        for _ in range(samples):
            lengths += inspect(ex, job, data).length
        var middle = perf_counter_ns()
        for _ in range(samples):
            checksum += Int64(complete(ex, job, data)[0])
        var end = perf_counter_ns()
        assert_equal(lengths, samples * n)
        assert_equal(checksum, Int64(samples) * Int64(first + offset))
        print("reuse", n, first, offset, samples, (middle-begin)//samples, (end-middle)//samples)


def measure_reuse[E: Execution](mut ex: E) raises:
    for n in [257, 65537, 257]:
        var xs = List[Int32](length=n, fill=9)
        repeated(ex, source(xs), xs[0], 3)
        xs[0] = -1
        repeated(ex, source(xs), xs[0], 7)


def measure_calibration[E: Execution](mut ex: E) raises:
    from fp._internal.measurement import _measure, _calls
    var job = slot[0]().zip_with(slot[1](), add[.int32]())
    ex._tuning().interpolate = True
    for n in [257, 65537, 4097]:
        var xs = List[Int32](length=n, fill=2)
        var ys = List[Int32](length=n, fill=5)
        var start = perf_counter_ns()
        var info = ex.explain(job, Dense(), source(xs), source(ys))
        if not info.interpolation_bounds():
            info = ex.calibrate(job, Dense(), source(xs), source(ys))
        var training = perf_counter_ns() - start

        def run(mut executor: E) raises {imm job, imm xs, imm ys} -> List[Int32]:
            return executor.run(job, Dense(), source(xs), source(ys))

        var (timing, answer) = _measure(ex, run, _calls(n))
        assert_equal(answer[n-1], 7)
        assert_equal(info.calibrated, n != 4097)
        assert_equal(Bool(info.interpolation_bounds()), n == 4097)
        print("calibration", n, training, Int(timing.warm), info.calibrated)
