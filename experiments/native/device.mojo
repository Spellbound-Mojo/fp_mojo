"""Run the same native trials with MAX staging and current mirrors."""

from max.gpu.host import DeviceContext
from fp_gpu import Backend, Executor, source
from measure import measure_reuse, measure_calibration
from placement import compare, inputs, staged, sweep, profile


def main() raises:
    var ctx = DeviceContext()
    var ex = Executor(ctx)
    var scalar = Executor(ctx, force=Backend.scalar)
    var simd = Executor(ctx, force=Backend.simd)
    var gpu = Executor(ctx, force=Backend.device)
    measure_reuse(gpu)
    staged(ex, scalar, simd, gpu)
    for n in [257, 4097, 65537]:
        for step in [1, 3]:
            var xs = inputs(n, step)
            var mirror = ex.upload(xs)
            ex.finish()
            compare(ex, scalar, simd, gpu, source(xs, mirror), step)

    var tuned = Executor(ctx)
    comptime types = (DType.int16, DType.int32)
    comptime for i in range(len(types)):
        def visit(xs: List[Scalar[types[i]]], step: Int, train: Bool) raises {mut tuned, mut scalar, mut simd, mut gpu}:
            profile(tuned, scalar, simd, gpu, source(xs), step, train)
            var mirror = tuned.upload(xs)
            tuned.finish()
            profile(tuned, scalar, simd, gpu, source(xs, mirror), step, train)
        sweep[types[i]](visit)
    measure_calibration(tuned)
