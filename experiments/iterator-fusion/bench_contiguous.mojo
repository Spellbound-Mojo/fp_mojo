"""Compare run-length consumers on the same preallocated native integers."""

from std.sys import argv, simd_width_of
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from bench_algebra import mix
from bench_segments import native_score, weight
from fp.iteration import run_lengths, sum_by
from fp.iteration._contiguous import _SpanCursor, _contiguous_runs
from fp.iteration._views import _IntSpan
from indexed_pairs import Limit
from indexed_segments import Keys


@no_inline
def consume[width: Int](items: Span[Int, _]) -> Int:
    comptime if width == -1:
        return native_score[True](_IntSpan(items), 0)
    elif width == 0:
        return sum_by(run_lengths(_SpanCursor(items)), weight)
    else:
        return sum_by(_contiguous_runs[width](_SpanCursor(items)), weight)


def sample(n: Int, size: Int) -> List[Int]:
    var data = List[Int](capacity=n)
    if size > 0:
        var keys = Keys(0, n, size)
        for i in range(n):
            data.append(keys[i])
    else:
        # Irregular runs spanning both sides of a vector boundary.
        var state = 17
        while len(data) < n:
            state = mix(state)
            var key = (state >> 16) & 7
            var count = 1 << ((state >> 8) % 8)
            for _ in range(min(count, n - len(data))):
                data.append(key)
    return data^


def main() raises:
    var n = Int(String(argv()[1])) if len(argv()) > 1 else Limit
    var rounds = Int(String(argv()[2])) if len(argv()) > 2 else 1
    assert_true(0 <= n <= Limit and rounds > 0)
    print("Int64 lanes", simd_width_of[DType.int64]())
    for size in [1, 2, 7, 16, 64, 257, 4096, Limit, 0]:
        var data = sample(n, size)
        var items = Span(data)
        var expected = consume[-1](items)
        for trial in range(rounds):
            for code in range(5):
                # Rotate the first contender. Time traversal and reduction only.
                comptime for route in range(5):
                    if (code + trial) % 5 == route:
                        comptime width = (-1, 0, 1, 4, 8)[route]
                        var begin = perf_counter_ns()
                        var result = consume[width](items)
                        var elapsed = Int(perf_counter_ns() - begin)
                        assert_equal(result, expected)
                        print("runs", size, width, trial, elapsed, result)
