"""Compare selection pipelines with loops that call the same callbacks."""

from std.sys import argv
from std.testing import assert_true
from bench_algebra import mix, paired
from bench_fusion import dense, even, selected, sparse
from fp.iteration import iterated


def rare(var value: Int) -> Optional[Int]:
    return Optional(mix(value)) if sparse(value) else None


enum Route:
    case direct
    case pulls
    case summed


comptime Select = def(var Int) thin -> Optional[Int]


@no_inline
def single[path: Route, choose: Select](n: Int, seed: Int) -> Int:
    var total = 0
    comptime if path == .direct:
        for i in range(seed, seed + n):
            if case .some(value) = choose(i):
                total += value
    elif path == .pulls:
        for value in iterated(range(seed, seed + n)).filter_map[Int, Int](choose):
            total += value
    else:
        return iterated(range(seed, seed + n)).filter_map[Int, Int](choose).sum()
    return total


@no_inline
def composed[library: Bool, twice: Bool](n: Int, seed: Int) -> Int:
    comptime if library:
        var items = iterated(range(seed, seed + n)).filter_not(even).filter_map(selected)
        comptime if twice:
            return items^.filter_map(selected).sum()
        else:
            return items^.filter(dense).map(mix).sum()
    else:
        var total = 0
        for i in range(seed, seed + n):
            if even(i):
                continue
            guard case .some(x) = selected(i) else:
                continue
            comptime if twice:
                if case .some(y) = selected(x):
                    total += y
            else:
                if dense(x):
                    total += mix(x)
        return total


@no_inline
def captured[library: Bool](n: Int, seed: Int) -> Int:
    def choose(var x: Int) {seed} -> Optional[Int]:
        return selected(x + seed)

    comptime if library:
        return iterated(range(n)).filter_map(choose).sum()
    else:
        var total = 0
        for i in range(n):
            if case .some(value) = choose(i):
                total += value
        return total


def main() raises:
    var n = Int(String(argv()[1])) if len(argv()) > 1 else 1 << 20
    assert_true(n >= 0)
    paired[single[.direct, selected], single[.summed, selected]]("dense", n)
    paired[single[.direct, rare], single[.summed, rare]]("sparse", n)
    paired[single[.direct, selected], single[.pulls, selected]]("dense_pulls", n)
    paired[single[.direct, rare], single[.pulls, rare]]("sparse_pulls", n)
    paired[composed[False, False], composed[True, False]]("filter_map_filter", n)
    paired[composed[False, True], composed[True, True]]("two_filter_maps", n)
    paired[captured[False], captured[True]]("captured", n)
