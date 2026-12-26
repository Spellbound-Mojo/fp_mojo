"""Separate the one-time cost of profiling from the cost of repeated queries."""

from std.sys import argv
from std.sys.defines import get_defined_int
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from fp.iteration._sources import _IndexedView, _SpanView
from fp.iteration._indexed_count import _count_equal
from fp.iteration._profile import _IntegerProfile
from indexed_pairs import Limit
from indexed_properties import cases, clipped_counts, expected, key, pattern, query
from bench_algebra import raw_sample


comptime Width = -8


@no_inline
def batch[V: _IndexedView](view: V, queries: Int, seed: Int) -> Int where V.Element == Int:
    var checksum = 0
    for i in range(seed, seed + queries):
        checksum += _count_equal(view, key(i, len(view) // abs(Width)))
    return checksum


@no_inline
def direct(items: Span[Int, _], queries: Int, seed: Int) -> Int:
    var checksum = 0
    for i in range(seed, seed + queries):
        var target = key(i, len(items) // abs(Width))
        for x in items:
            checksum += Int(x == target)
    return checksum


def measure(data: List[Int], seed: Int) raises:
    var before = perf_counter_ns()
    var copy = data.copy()
    var copied = perf_counter_ns()
    var profile = _IntegerProfile[.int](copy^)
    var prepared = perf_counter_ns()
    print("setup", copied - before, prepared - copied)
    var plain = _SpanView(Span(data))
    comptime for q in range(2):
        comptime queries = (1, 32)[q]
        comptime only = get_defined_int["FP_PROPERTIES_QUERIES", 0]()
        comptime if only != 0 and only != queries:
            continue
        var want = 0
        for i in range(seed, seed + queries):
            want += expected(i, len(data), Width)
        for offset in range(3):
            var route = (seed + offset) % 3
            var start = perf_counter_ns()
            var result: Int
            if route == 0:
                result = direct(Span(data), queries, seed)
            elif route == 1:
                result = batch(plain, queries, seed)
            else:
                result = batch(profile, queries, seed)
            var elapsed = perf_counter_ns() - start
            assert_equal(result, want)
            print("batch", queries, route, elapsed)
            var label = "native" if route == 0 else ("plain" if route == 1 else "indexed")
            raw_sample(String("count_") + String(queries), seed, label, Int(elapsed), result)


def main() raises:
    var repeats = Int(String(argv()[1])) if len(argv()) > 1 else 1
    assert_true(1 <= repeats <= 9)
    for spec in cases():
        var (n, width, queries) = spec
        var counts = clipped_counts(n, width)
        for i in range(queries):
            var want = expected(i, n, width)
            assert_equal(query[True](i, n, width), want)
            assert_equal(query[False](i, n, width), want)
            assert_equal(query[True, True](i, n, width), counts[i % 7])
            assert_equal(query[False, True](i, n, width), counts[i % 7])
    var view = pattern(Limit, Width)
    var data = List[Int](capacity=Limit)
    for i in range(Limit):
        data.append(view[i])
    for seed in range(repeats):
        measure(data, seed)
    print("properties host: ok")
