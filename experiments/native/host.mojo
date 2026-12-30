"""Compare native scalar and SIMD choices on ordinary host data."""

from fp.arrays import Backend, Executor
from measure import measure_reuse
from placement import staged


def main() raises:
    var ex = Executor()
    measure_reuse(ex)
    var scalar = Executor(force=Backend.scalar)
    var simd = Executor(force=Backend.simd)
    var gpu = Executor(force=Backend.device)
    staged(ex, scalar, simd, gpu)
