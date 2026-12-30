"""Run the same numerical jobs on the two host backends."""

from fp.arrays import Backend, Executor
from jobs import host_binary, statistics, tensors


def main() raises:
    tensors()
    host_binary[.float32]()
    host_binary[.float64]()
    var ex = Executor()
    for backend in [Backend.scalar, Backend.simd]:
        ex.force = backend
        statistics(ex)
    packed_cdf[.float32, 4]()
    packed_cdf[.float32, 8]()
    packed_cdf[.float64, 2]()


def packed_cdf[d: DType, width: SIMDLength]() raises:
    """Use the existing indexed API when each position is already a SIMD value."""
    from fp.arrays import Dense, run
    from fp_numax import indexed
    from numax.special import ndtr
    from std.testing import assert_true

    comptime Pack = SIMD[d, width]
    var rows = List[Pack](length=3, fill=0)
    for i in range(len(rows)):
        for j in range(width):
            rows[i][j] = Scalar[d](i * width + j - width) / Scalar[d](width)
    var job = indexed().map[ndtr]().specialize[Pack]()
    var out = List[Pack](length=len(rows), fill=-1)
    run(job.bind(indexed(rows)), Dense(), out)
    for i in range(len(rows)):
        for j in range(width):
            assert_true(abs(out[i][j] - ndtr(rows[i][j])) < Scalar[d](1e-6))
