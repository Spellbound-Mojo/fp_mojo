"""Identical signed input, independent reference loops and guards for CPU and device."""

from std.testing import assert_true
from bench_algebra import mix
from fp.iteration._lanes import _Keep
from support.lanes import _Less, _matching
from fp.iteration._selection import _Rule
from indexed_pairs import Limit


comptime Guard = 32
comptime Sentinel = 123456789
comptime Dense = 120
comptime Sparse = -120


# This workload uses a strict signed threshold on both host and device.
comptime Below = _Rule[_Less[.int32], _Keep[.int32]]
comptime Automatic = -2


@inline(.always)
def below(upper: Int32) -> Below:
    return _matching(_Less(upper))


def shapes() -> List[Tuple[Int, Int]]:
    return [
        (0, Dense), (1, Sparse), (2, Dense), (7, 0), (8, 128), (9, -128),
        (31, -128), (32, 128), (33, 0), (127, Sparse), (128, Dense), (129, 0),
        (1023, 0), (1024, Dense), (1025, Sparse), (32769, 0),
        (Limit - 1, Sparse), (Limit, Sparse), (Limit, Dense),
    ]


struct Sample(Movable):
    var values: List[Int32]
    var upper: Int32
    var packed: List[Int32]
    var prefix: List[Int64]
    var count: Int
    var total: Int64

    def __init__(out self, n: Int, cutoff: Int) raises:
        assert_true(0 <= n <= Limit and -128 <= cutoff <= 128)
        self.upper = Int32(cutoff)
        self.values = List[Int32](capacity=n)
        for i in range(n):
            self.values.append(Int32((mix(i + 17) >> 20) - 128))
        self.packed = List[Int32](length=n + Guard, fill=Sentinel)
        self.prefix = List[Int64](length=n + Guard, fill=Sentinel)
        self.total = 0
        self.count = 0
        for i in range(n):
            var x = self.values[i]
            if x < self.upper:
                self.packed[self.count] = x
                self.count += 1
                self.total += Int64(x)
            self.prefix[i] = self.total
