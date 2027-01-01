"""Check where a transformed consumer may regroup adjacent partial states."""

from fp.algebra import IntSumMonoid, ProductMonoid, SIMDSumMonoid
from fp.iteration import count, fold, sum
from std.testing import assert_equal, assert_true


def even(x: Int) -> Bool:
    return x % 2 == 0


def square(x: Int) -> Int:
    return x * x


def finish(var n: Int) -> Int:
    return n + 1


def part(lo: Int, hi: Int) raises -> Int:
    return fold(range(lo, hi), sum().contramap(square).filter(even))


def main() raises:
    var answer = fold(range(7), sum().contramap(square).filter(even).map(finish))
    assert_equal(answer, 57)
    for split in range(8):
        var a = part(0, split)
        var b = part(split, 7)
        assert_equal(finish(IntSumMonoid.combine(a, b)), answer)
        # Finalization is once per answer, even on an empty segment.
        assert_true(IntSumMonoid.combine(finish(a), finish(b)) != answer)

    var first = fold(range(1, 5), sum().take(1))
    var left = fold(range(1, 3), sum().take(1))
    var right = fold(range(3, 5), sum().take(1))
    assert_equal(first, 1)
    assert_equal(IntSumMonoid.combine(left, right), 4)

    # The two components use different native accumulator types.
    comptime Pair = ProductMonoid[SIMDSumMonoid[.int32, 1], IntSumMonoid]
    var xs: List[Int32] = [3, -5, 2, 8, 1]
    var expected = fold(xs.copy(), sum[.int32, 1]() & count[Int32]())
    assert_equal(expected, (Int32(9), 5))
    for cut in range(len(xs) + 1):
        var a = Pair.empty()
        var b = Pair.empty()
        for i in range(len(xs)):
            if i < cut:
                a = Pair.combine(a^, (xs[i], 1))
            else:
                b = Pair.combine(b^, (xs[i], 1))
        assert_equal(Pair.combine(a^, b^), expected)
