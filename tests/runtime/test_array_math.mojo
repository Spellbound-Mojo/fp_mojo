"""Named stages retain element type, guard safety, operand order and tails."""

from std.testing import assert_equal
from fp.arrays import (
    slot, add, subtract, multiply, convert, absolute, square, square_root,
    positive_quotient, source, Dense, Executor, Execution, Backend,
)


def check_math[E: Execution](mut executor: E) raises:
    var xs = List[Int16](length=1031, fill=2)
    xs[0] = Int16.min
    xs[1] = 0
    var ys = List[Int32](length=1030, fill=3)
    var job = slot[0]().map(convert[.int16, .int32]()).map(add(Int32(1))).map(
        multiply(Int32(2))
    ).zip_with(slot[1](), subtract[.int32]()).map(positive_quotient(Int32(60)))
    var result: List[Int32] = executor.run(job, Dense(), source(xs), source(ys))
    assert_equal(len(result), len(ys))
    assert_equal(result[0], 0)
    assert_equal(result[1], 0)
    assert_equal(result[1029], 20)
    var fs = List[Float32](length=1031, fill=-3)
    var roots = slot[0]().map(absolute[.float32]()).map(square[.float32]()).map(square_root[.float32]())
    assert_equal(executor.run(roots, Dense(), fs)[1030], 3.0)


def main() raises:
    for backend in [Backend.scalar, Backend.simd]:
        var ex = Executor(force=backend)
        check_math(ex)
