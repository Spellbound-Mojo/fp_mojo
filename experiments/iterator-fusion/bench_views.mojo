"""Compare fused index transformations with native loops on the same inputs."""

from std.os import abort
from std.sys import argv
from std.testing import assert_true
from bench_algebra import mix, paired
from bench_fusion import combine
from fp.iteration import sum as total_of
from fp.iteration._views import _gather
from indexed_pairs import Limit, cases, check_host, indexed_sum, window
from indexed_transforms import check_pattern, original_position, pattern, picks, sampled


@no_inline
def stride_native(n: Int, seed: Int) -> Int:
    var total = 0
    for k in range((n + 1) // 2):
        var i = 2 * ((n + 1) // 2 - 1 - k)
        total += mix(combine(seed + i, i))
    return total


@no_inline
def stride_indexed(n: Int, seed: Int) -> Int:
    return indexed_sum(sampled(window(seed, 0, n)))


@no_inline
def stride_cursor(n: Int, seed: Int) -> Int:
    return total_of(sampled(window(seed, 0, n))._cursor())


@no_inline
def repeat_native(n: Int, seed: Int) -> Int:
    var total = 0
    for i in range(n + n % 2):
        var j = original_position(n, i)
        total += mix(combine(seed + j, j))
    return total


@no_inline
def repeat_indexed(n: Int, seed: Int) -> Int:
    return indexed_sum(pattern(window(seed, 0, n)))


@no_inline
def gather_sum[indexed: Bool](n: Int, seed: Int) -> Int:
    # Time the entire operation on both paths, including creating and checking ids.
    var ids = picks(n)
    comptime if indexed:
        try:
            return indexed_sum(_gather(pattern(window(seed, 0, n)), Span(ids)))
        except:
            abort("invalid gather")
    else:
        for i in ids:
            if i < 0 or i >= n + n % 2:
                abort("invalid gather")
        var total = 0
        for i in ids:
            var j = original_position(n, i)
            total += mix(combine(seed + j, j))
        return total


def main() raises:
    var n = Int(String(argv()[1])) if len(argv()) > 1 else Limit
    assert_true(0 <= n <= Limit)
    for data in cases():
        var expected = check_host(data, data.view())
        _ = check_pattern(data, expected, picks(len(expected)))
    paired[stride_native, stride_indexed]("stride", n)
    paired[stride_native, stride_cursor]("stride_cursor", n)
    paired[repeat_native, repeat_indexed]("repeat", n)
    paired[gather_sum[False], gather_sum[True]]("gather", n)
