"""Integral sums use the projected dtype and keep partial maps guarded."""
from fp import indexed
from fp.arrays import Backend, Executor
from std.testing import assert_equal


def positive(var x: Int32) -> Bool:
    return x > 0


def quotient(var x: Int32) -> Int64:
    return 60 // Int64(x)


def main() raises:
    var total = indexed().sum()
    var xs: List[Int32] = [0, 3, -1, 4, 0]
    var ys: List[UInt8] = [2, 3, 4]
    var result = total.run(xs)
    comptime assert type_of(result) == Int32
    assert_equal(result, 6)
    var other = total.run(Span(ys))
    comptime assert type_of(other) == UInt8
    assert_equal(other, 9)
    assert_equal(total.run(List[Int32]()), 0)

    var selected = indexed().filter[positive]().map[quotient]().sum()
    var ex = Executor()
    var full = List[Int32](length=65, fill=1)
    for backend in [Backend.scalar, Backend.simd]:
        var forced = Executor(force=backend)
        assert_equal(forced.run(total, full), 65)
    var guarded = ex.run(selected, xs)
    comptime assert type_of(guarded) == Int64
    assert_equal(guarded, 35)
    var rejected: List[Int32] = [0, -1]
    var divisors: List[Int32] = [2, 5]
    assert_equal(selected.run(rejected), 0)
    assert_equal(selected.run(List[Int32]()), 0)
    assert_equal(indexed().map[quotient]().sum().run(divisors), 42)
