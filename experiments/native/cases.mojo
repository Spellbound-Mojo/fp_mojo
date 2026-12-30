"""Reference values for direct scalar, SIMD and device checks."""

from std.collections import Array


def sample(i: Int) -> Int:
    var values: Array[Int, 5] = [0, 2, 4, 0, 3]
    return values[i % 5]


def expected(numerator: Int, i: Int) -> Int:
    var x = sample(i)
    return numerator // x if x > 0 else 0
