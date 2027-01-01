"""Run the same numerical jobs on the two host backends."""

from fp.arrays import Backend, Executor
from numax.core import Dual, FloatLike
from fp.numax import indexed
from jobs import combine, host_binary, statistics, tensors, twice
from ordered import check as check_ordered
from selection import check as check_selection
from producers import check as check_producers
from local_values import check as check_local
from composition import check as check_composition
from parameters import check as check_parameters
from destinations import check as check_destinations
from shapes import check as check_shapes
from resident import check as check_resident


def main() raises:
    tensors()
    from numax.core.tensor import Static
    var sample = Static[.int32, 1]()
    check_ordered(sample.context())
    check_selection(sample.context())
    check_producers(sample.context())
    check_local(sample.context())
    check_composition(sample.context())
    check_parameters(sample.context())
    check_destinations(sample.context())
    check_shapes(sample.context())
    check_resident(sample.context())
    host_binary[.float32]()
    host_binary[.float64]()
    var ex = Executor()
    for backend in [Backend.scalar, Backend.simd]:
        ex.force = backend
        statistics(ex)
    packed_cdf[.float32, 4]()
    packed_cdf[.float32, 8]()
    packed_cdf[.float64, 2]()
    transformed[.float64, 1]()
    transformed[.float32, 4]()


def increment[T: FloatLike](x: T) -> T:
    return x + T.one()


def transformed[d: DType, w: SIMDLength]() raises:
    """Keep the same noncommuting transforms over scalars and packs with tangents."""
    from std.testing import assert_equal

    comptime T = SIMD[d, w]
    comptime D = Dual[T]
    var xs = [D(T.constant(2), T.one())]
    var ys = [D.constant(3)]
    var left = indexed().map[twice]().map[increment]()
    var right = indexed[1]().map[increment]().map[twice]()
    var job = left.zip_with[combine](right).map[twice]().map[increment]()
    var unary = left.specialize[D]().bind(indexed(xs)).into_binding()
    var binary = job.specialize[D]().bind(indexed(xs), indexed(ys)).into_binding()
    guard case .some(a) = unary.at(0) else:
        raise Error("missing unary result")
    guard case .some(b) = binary.at(0) else:
        raise Error("missing zip result")
    assert_equal(a.value, T.constant(5))
    assert_equal(a.deriv, T.constant(2))
    assert_equal(b.value, T.constant(67))
    assert_equal(b.deriv, T.constant(40))


def packed_cdf[d: DType, width: SIMDLength]() raises:
    """Use the existing indexed API when each position is already a SIMD value."""
    from fp.arrays import Dense, run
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
