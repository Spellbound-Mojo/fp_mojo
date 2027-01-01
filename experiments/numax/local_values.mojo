"""Carry local values between independent reads without tensor encodings."""

from fp.data import Err, Ok, Result
from fp.arrays import add, stage
from fp.functions import first, flip, flow, tupled
from fp.numax import indexed
from max.gpu.host import DeviceContext
from numax.core import Dual
from numax.core.tensor import asarray
from std.testing import assert_equal


def positive(var x: Int32) -> Optional[Int32]:
    if x > 0:
        return x
    return None


def classify(var x: Optional[Int32]) -> Result[Int32, Int32]:
    if x:
        return Ok(x.value())
    return Err(Int32(7))


def branch(var x: Result[Int32, Int32]) -> Int32:
    def success(value: Int32) -> Int32:
        return 2 * value

    def failure(code: Int32) -> Int32:
        return 1 - code

    return x.fold(success, failure)


def score(var x: Result[Int32, Int32]) -> Int32:
    return x^.value_or(lambda (code: Int32) -> Int32: -code)


def pair(var x: Int32) -> Tuple[Int32, Int32]:
    return (x, 1 - x)


def difference(var p: Tuple[Int32, Int32]) -> Int32:
    return p[0] - p[1]


def seed(var x: Int32) -> Dual[Float32]:
    return Dual(Float32(x), Float32(1))


def square(var x: Dual[Float32]) -> Dual[Float32]:
    return x * x


def tangent(var x: Dual[Float32]) -> Float32:
    return x.deriv


def check(ctx: DeviceContext.Unknown) raises:
    var values: List[Int32] = [-3, 0, 5]
    var x = asarray(Span(values), ctx)
    var scores = indexed().map[positive]().map[classify]().map[score]()
    var expected: List[Int32] = [-7, -7, 5]
    assert_equal(scores.run(x).to_host(), expected)
    assert_equal(scores.run(values), expected)
    assert_equal(scores^.sum().run(x), Int32(-9))
    var branches = indexed().map[positive]().map[classify]().map[branch]()
    assert_equal(branches.run(x).to_host(), [Int32(-6), -6, 10])
    var parts = indexed().map[pair]().map[difference]()
    assert_equal(parts.run(x).to_host(), [Int32(-7), -1, 9])
    var gradients = indexed().map[seed]().map[square]().map[tangent]()
    assert_equal(gradients.run(x).to_host(), [Float32(-6), 0, 10])

    # Changing the order or dropping the capture changes all three answers.
    var transform = flow(first[Int32](add(Int32(4))), tupled(flip(stage[subtract]())))
    var swapped = indexed().map[pair]().map(transform^)
    assert_equal(swapped.run(x).to_host(), [Int32(3), -3, -13])
    assert_equal(swapped.run(x).to_host(), swapped.run(values))


def subtract(var a: Int32, var b: Int32) -> Int32:
    return a - b
