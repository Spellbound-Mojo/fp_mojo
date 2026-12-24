"""One traversal for totals and stable extrema over the same pair of integer ranges."""

from std.sys import argv
from std.testing import assert_true
from bench_algebra import paired
from indexed_consumers import Summary, check, reference, summarize, totals, workloads
from indexed_pairs import Limit, window
from bench_fusion import combine


@no_inline
def native_totals(n: Int, seed: Int) -> Int:
    var total = 0
    var count = 0
    for i in range(n):
        total += combine(seed + i, i)
        count += 1
    return total + count


@no_inline
def paired_totals[indexed: Bool](n: Int, seed: Int) -> Int:
    var result = totals[indexed](window(seed, 0, n))
    return result[0] + result[1]


def checksum(result: Summary.Value) -> Int:
    var value = result[0][0] + result[0][1]
    if result[1][0]:
        value += result[1][0].value()[0] + result[1][0].value()[1]
    if result[1][1]:
        value += result[1][1].value()[0] + result[1][1].value()[1]
    return value


@no_inline
def native_summary(n: Int, seed: Int) -> Int:
    return checksum(reference(seed, 0, n))


@no_inline
def product[indexed: Bool](n: Int, seed: Int) -> Int:
    return checksum(summarize[indexed](window(seed, 0, n)))


def main() raises:
    var n = Int(String(argv()[1])) if len(argv()) > 1 else Limit
    assert_true(0 <= n <= Limit)
    for data in workloads():
        _ = check(data)
    paired[native_totals, paired_totals[False]]("totals_cursor", n)
    paired[native_totals, paired_totals[True]]("totals_indexed", n)
    paired[native_summary, product[False]]("summary_cursor", n)
    paired[native_summary, product[True]]("summary_indexed", n)
