"""Cost of repeated placement inspection as a calibration curve grows."""

from fp._internal.measurement import _measure
from std.testing import assert_true
from fp.arrays import Dense, DenseCosts, EstimateSource, Executor, Report, add, slot


@no_inline
def inspect(ex: Executor, xs: List[Int32]) raises -> Report:
    return ex.explain(slot[0]().map(add(Int32(1))), Dense(), xs)


def measure(mut ex: Executor, n: Int, kind: EstimateSource) raises -> Int:
    var xs = List[Int32](length=n, fill=1)

    def once(mut executor: Executor) raises {imm xs} -> Report:
        return inspect(executor, xs)

    var (timing, info) = _measure(ex, once, 10000)
    assert_true(info.estimate_source() == kind)
    return Int(timing.warm)


def main() raises:
    print("samples exact_ns gap_ns miss_ns")
    for size in [0, 1, 32, 256]:
        var ex = Executor()
        ex.tuning.interpolate = True
        var last = 128
        for i in range(size):
            last = 128 + 2*i
            var xs = List[Int32](length=last, fill=1)
            ex.tuning.record(inspect(ex, xs), DenseCosts(1, 2, 3, 0, 0, 0, 0))
        print(size, measure(ex, last, EstimateSource.exact if size else EstimateSource.absent),
              measure(ex, last - 1, EstimateSource.interpolated if size > 1 else EstimateSource.absent),
              measure(ex, last + 1, EstimateSource.absent))
