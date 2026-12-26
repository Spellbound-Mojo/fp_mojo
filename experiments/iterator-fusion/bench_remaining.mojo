"""Measure List growth with and without an exact remaining input length."""

from std.iter import Iterator, iter
from std.sys import argv
from std.sys.defines import get_defined_string
from std.testing import assert_equal, assert_true
from bench_algebra import mix, paired
from bench_fusion import combine
from fp.iteration import collect_list, iterated


@fieldwise_init
struct HiddenLength[I: Iterator](Iterator):
    """Keep the same pulls while withholding one range's length from zip."""
    comptime Element = Self.I.Element
    var source: Self.I

    @inline(.always)
    def __next__(mut self) raises StopIteration -> Self.Element:
        return self.source.__next__()


enum Route:
    case direct
    case exact
    case unknown


def pipeline[I: Iterator](n: Int, seed: Int, var right: I) -> List[Int] where I.Element == Int:
    var pairs = iterated(range(seed, seed + n + 1)).zip_with(right^, combine)
    return collect_list(pairs^.map(mix).scan_left(combine, seed))


@no_inline
def materialize[route: Route](n: Int, seed: Int) -> List[Int]:
    comptime if route == .direct:
        var outputs = List[Int](capacity=n + 1)
        var carry = seed
        outputs.append(carry)
        for i in range(n):
            carry = combine(carry, mix(combine(seed + i, i)))
            outputs.append(carry)
        return outputs^
    elif route == .unknown:
        return pipeline(n, seed, HiddenLength(iter(range(n))))
    else:
        return pipeline(n, seed, iter(range(n)))


def checksum[route: Route](n: Int, seed: Int) -> Int:
    var outputs = materialize[route](n, seed)
    var total = 0
    for value in outputs:
        total += value
    return total


def main() raises:
    # Sharing a driver across source types can change which callbacks inline.
    # Select at compile time so the unused specialization is absent entirely.
    comptime only = get_defined_string["FP_REMAINING_CASE", "all"]()
    comptime assert only == "all" or only == "exact" or only == "unknown"
    var n = Int(String(argv()[1])) if len(argv()) > 1 else 1 << 20
    assert_true(n >= 0)
    var expected = materialize[.direct](n, 17)
    comptime for i in range(2):
        comptime route = (Route.exact, Route.unknown)[i]
        comptime label = ("exact", "unknown")[i]
        comptime if only == "all" or only == label:
            var outputs = materialize[route](n, 17)
            assert_equal(outputs, expected)
            print(label, len(outputs), outputs.capacity())
            paired[checksum[.direct], checksum[route]](String(label), n)
