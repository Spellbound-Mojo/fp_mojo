"""Time a completed dense widening map over a borrowed unit-stride slice."""

from std.time import perf_counter_ns
from std.testing import assert_equal
from fp.arrays import Dense, Expression, indexed, run
from fp.callables import Unary
from fp.iteration._cpu_lanes import _write_map
from fp.iteration._lanes import _Keep


@fieldwise_init
struct Shift(Unary):
    comptime Arg = Int16
    comptime Out = Int32
    var offset: Int32

    def call(self, var arg: Int16) -> Int32:
        return Int32(arg) + self.offset


@no_inline
def materialize[automatic: Bool](
    source: List[Int16], offset: Int32, mut out: List[Int32],
) raises:
    var job = Expression(indexed(Span(source))).slice(1, len(source)).map(Shift(offset))
    comptime if automatic:
        run(job, Dense(), out)
    else:
        _write_map[1](job._binding._view, _Keep[.int32](), out)


def measure[automatic: Bool](source: List[Int16], mut out: List[Int32]) raises:
    var checksum = Int64(0)
    var start = perf_counter_ns()
    for i in range(256):
        materialize[automatic](source, Int32(i), out)
        checksum += Int64(out[i])
    print(automatic, (perf_counter_ns() - start) / 256, checksum)


def main() raises:
    var source = List[Int16]()
    for i in range(131072):
        source.append(Int16(i % 13 - 6))
    var out = List[Int32](length=len(source), fill=-1)
    for _ in range(3):
        measure[False](source, out)
        measure[True](source, out)
    for i in range(len(out) - 1):
        assert_equal(out[i], Int32(source[i+1]) + 255)
    assert_equal(out[len(out)-1], Int32(-1))
