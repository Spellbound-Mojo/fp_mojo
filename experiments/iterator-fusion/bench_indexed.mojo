"""Compare direct, ordered and counted sums over identical range pairs."""

from std.os import abort
from std.sys import argv
from std.testing import assert_true
from bench_algebra import paired
from bench_fusion import combine
from fp.iteration import iterated
from indexed_pairs import pairs, Limit, cases, check_host, indexed_sum


@no_inline
def direct(n: Int, seed: Int) -> Int:
    var total = 0
    for i in range(n):
        total += combine(seed + i, i)
    return total


@no_inline
def ordered(n: Int, seed: Int) -> Int:
    return iterated(range(seed, seed + n)).zip_with(range(n), combine).sum()


@no_inline
def counted(n: Int, seed: Int) -> Int:
    try:
        return indexed_sum(pairs(seed, seed + n, 0, n))
    except:
        abort("unexpected invalid range pair")


def main() raises:
    var n = Int(String(argv()[1])) if len(argv()) > 1 else Limit
    assert_true(0 <= n <= Limit)
    for data in cases():
        _ = check_host(data, data.view())
    paired[direct, ordered]("ordered", n)
    paired[direct, counted]("counted", n)
