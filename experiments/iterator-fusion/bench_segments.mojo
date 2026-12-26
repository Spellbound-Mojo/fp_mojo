"""Compare one-pass streams and independent positions with native loops."""

from std.sys import argv
from std.testing import assert_true
from bench_algebra import paired
from fp.iteration import run_lengths, sum as total_of, sum_by
from fp.iteration.runs import _reduce_runs
from fp.iteration._sources import _IndexedView
from fp.iteration._segments import _adjacent
from fp.iteration._views import _MapView
from fp.iteration._view_facts import _int_at
from indexed_consumers import Totals
from indexed_pairs import Limit, indexed_sum
from indexed_segments import Edges, Heads, Keys, Record, amount, check, edge, inputs, records


@no_inline
def adjacent_native(n: Int, seed: Int) -> Int:
    var keys = Keys(seed, n, 7)
    var total = 0
    if n > 0:
        var previous = keys[0]
        for i in range(1, n):
            var current = keys[i]
            total += edge(previous, current)
            previous = current
    return total


@no_inline
def adjacent[indexed: Bool](n: Int, seed: Int) -> Int:
    var keys = Keys(seed, n, 7)
    comptime if indexed:
        return indexed_sum(Edges(keys^))
    else:
        return total_of(_adjacent[Int, Int, edge](keys^._cursor()))


def weight(var run: Tuple[Int, Int]) -> Int:
    return (run[0] + 1) * run[1] * run[1]


def score(var run: Record) -> Int:
    return weight((run[0], run[1][1])) + (run[0] + 1) * run[1][0]


def sparse_score(var head: Optional[Record]) -> Int:
    if head:
        return score(head.unsafe_take())
    return 0


@no_inline
def native[width: Int, counts: Bool = False](n: Int, seed: Int) -> Int:
    return native_score[counts](Keys(seed, n, width), seed)


@inline(.always)
def native_score[counts: Bool, V: _IndexedView](keys: V, seed: Int) -> Int where V.Element == Int:
    var n = len(keys)
    if n == 0:
        return 0
    var key = _int_at(keys, 0)
    var total = 0
    var count = 0
    var result = 0
    for i in range(n):
        var current = _int_at(keys, i)
        if key != current:
            result += score((key, (total, count)))
            key = current
            count = 0
            total = 0
        count += 1
        comptime if not counts:
            total += amount(seed + i)
    return result + score((key, (total, count)))


@no_inline
def lengths(n: Int, seed: Int) -> Int:
    return sum_by(run_lengths(Keys(seed, n, 7)._cursor()), weight)


@no_inline
def grouped[width: Int, indexed: Bool](n: Int, seed: Int) -> Int:
    var values = records(Keys(seed, n, width))
    comptime if indexed:
        return indexed_sum(_MapView[Heads, Int, sparse_score](Heads(values^)))
    else:
        return sum_by(_reduce_runs[Int, Totals](values^._cursor()), score)


def main() raises:
    var n = Int(String(argv()[1])) if len(argv()) > 1 else Limit
    assert_true(0 <= n <= Limit)
    for data in inputs():
        check(data)
    paired[adjacent_native, adjacent[False]]("adjacent_cursor", n)
    paired[adjacent_native, adjacent[True]]("adjacent_indexed", n)
    paired[native[7, True], lengths]("run_lengths", n)
    comptime for route in range(3):
        comptime width = (1, 7, 257)[route]
        paired[native[width], grouped[width, False]]("runs_cursor_" + String(width), n)
        paired[native[width], grouped[width, True]]("runs_indexed_" + String(width), n)
