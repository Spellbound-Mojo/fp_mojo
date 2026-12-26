"""Measure manual projections when several loops share a native cursor type."""

from std.sys import argv
from std.testing import assert_true
from bench_algebra import mix, paired_case
from bench_fusion import combine, dense, even, sparse
from fp.iteration import iterated


@no_inline
def project[library: Bool, indexed: Bool, keep: def(Int) thin -> Bool](
    n: Int, seed: Int
) -> Int:
    var total = 0
    comptime if library:
        var items = iterated(range(seed, seed + n)).filter[Int](keep)
        comptime if indexed:
            for value in items^.map_with_index(combine, start=seed):
                total += value
        else:
            for value in items^.map(mix):
                total += value
    else:
        var rank = seed
        for i in range(seed, seed + n):
            if keep(i):
                comptime if indexed:
                    total += combine(rank, i)
                    rank += 1
                else:
                    total += mix(i)
    return total


def main() raises:
    var n = Int(String(argv()[1])) if len(argv()) > 1 else 1 << 20
    assert_true(n >= 0)
    comptime for i in range(3):
        comptime keep = (dense, even, sparse)[i]
        paired_case[("map_dense", "map_even", "map_sparse")[i],
                    project[False, False, keep], project[True, False, keep]](
            n
        )
        paired_case[("indexed_dense", "indexed_even", "indexed_sparse")[i],
                    project[False, True, keep], project[True, True, keep]](
            n
        )
