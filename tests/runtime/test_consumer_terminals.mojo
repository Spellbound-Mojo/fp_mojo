"""Standard consumers compose without retaining a source or copying its elements."""

from fp.algebra import IntProductMonoid
from fp.callables import BorrowCallable
from fp.iteration import (
    all, any, combine_all, count, fold, iterated, maximum, minimum, sum, partition,
)
from std.testing import assert_equal
from std.utils.numerics import nan


def stop(x: Int) raises StopIteration -> Bool:
    if x == 3:
        raise StopIteration()
    return x == 2


@fieldwise_init
struct Below(BorrowCallable):
    comptime Payload = Int
    comptime Result = Bool
    var limit: Int

    def invoke(self, ref payload: Int) -> Bool:
        return payload < self.limit


def checks() raises:
    var visits = 0
    def negative(x: Int) {ref visits} -> Bool:
        visits += 1
        return x < 0

    var (a, b) = iterated(range(5)).fold(any(stop) & all(negative))
    assert_equal(a, True)
    assert_equal(b, False)
    assert_equal(visits, 1)
    var answers = fold(range(0), any(Below(4)) & all(Below(3)))
    assert_equal(answers[0], False)
    assert_equal(answers[1], True)
    var caught = False
    try:
        _ = fold(range(3, 6), count() & any(stop))
    except error:
        comptime assert type_of(error) == StopIteration
        _ = error
        caught = True
    assert_equal(caught, True)


def check_extrema() raises:
    var zeros: List[Float32] = [-0.0, 0.0]
    var (lo, hi) = fold(zeros^, minimum[Float32]() & maximum[Float32]())
    assert_equal(Float32(1) / lo.value() < 0, True)
    assert_equal(Float32(1) / hi.value() < 0, True)

    var unordered: List[Float32] = [nan[DType.float32](), -1, 1]
    var (a, b) = fold(unordered^, minimum[Float32]() & maximum[Float32]())
    assert_equal(a.value() != a.value(), True)
    assert_equal(b.value() != b.value(), True)


def check_partition() raises:
    var low = partition(Below(2), sum(), count())
    var (split, high) = fold(range(6), partition(Below(4), low^, sum()))
    assert_equal(split[0], 1)
    assert_equal(split[1], 2)
    assert_equal(high, 9)
    var visits = 0
    def classify(x: Int) {ref visits} -> Bool:
        visits += 1
        return x == 1

    var (a, b) = fold(range(6), partition(classify, count().take(1), count().take(2)))
    assert_equal(a, 1)
    assert_equal(b, 2)
    assert_equal(visits, 3)


def main() raises:
    var flags: List[Bool] = [False, True, False]
    assert_equal(fold(flags^, count[Bool]()), 3)
    check_partition()
    check_extrema()
    checks()
    var empty = fold(range(0), (sum() & count()) & (minimum() & maximum()))
    assert_equal(empty[0][0], 0)
    assert_equal(empty[0][1], 0)
    assert_equal(Bool(empty[1][0]) or Bool(empty[1][1]), False)
    var items: List[Int32] = [1, 4, -5]
    var ans = fold(items^, sum[DType.int32, 1]() & (count[Int32]() & minimum[Int32]()))
    assert_equal(ans[0], 0)
    assert_equal(ans[1][0], 3)
    assert_equal(ans[1][1].value(), -5)
    var calls = 0
    def double(var x: Int) {ref calls} -> Int:
        calls += 1
        return x * 2
    var stats = iterated(range(1, 4)).map(double).fold(
        sum() & (maximum() & combine_all[IntProductMonoid]())
    )
    assert_equal(calls, 3)
    assert_equal(stats[0], 12)
    assert_equal(stats[1][0].value(), 6)
    assert_equal(stats[1][1], 48)
