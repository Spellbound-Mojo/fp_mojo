"""Compare native scalar and SIMD choices on ordinary host data."""

from fp.arrays import Backend, Executor, source
from measure import measure_reuse, measure_calibration
from placement import staged, sweep, profile


def main() raises:
    var ex = Executor()
    measure_reuse(ex)
    var scalar = Executor(force=Backend.scalar)
    var simd = Executor(force=Backend.simd)
    var gpu = Executor(force=Backend.device)
    staged(ex, scalar, simd, gpu)

    var tuned = Executor()
    comptime types = (DType.int16, DType.int32)
    comptime for i in range(len(types)):
        def visit(xs: List[Scalar[types[i]]], step: Int, train: Bool) raises {mut tuned, mut scalar, mut simd, mut gpu}:
            profile(tuned, scalar, simd, gpu, source(xs), step, train)
        sweep[types[i]](visit)
    measure_calibration(tuned)
