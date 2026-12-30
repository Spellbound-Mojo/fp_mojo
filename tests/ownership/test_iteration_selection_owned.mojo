"""A positional selection owns its source and reads only requested inputs."""

from std.itertools import take
from std.memory import ArcPointer
from std.testing import assert_equal
from fp.iteration import collect_list, compact
from fp.iteration._lanes import AtLeast, _LaneOp
from fp.iteration._selection import _Rule
from fp.iteration._selection_views import _select
from fp.iteration._sources import _IndexedView


@fieldwise_init
struct Readings(_IndexedView):
    # Test instrumentation. Results never depend on the trace.
    comptime Element = Int32
    var log: ArcPointer[List[Int]]

    def __len__(self) -> Int:
        return 6

    def _read(self, i: Int) -> Int32:
        self.log[].append(i)
        return Int32(i - 2)

    def __deinit__(deinit self):
        self.log[].append(-1)


@fieldwise_init
struct Observe(_LaneOp):
    comptime Input = DType.int32
    comptime Output = Self.Input
    var log: ArcPointer[List[Int]]

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        comptime for i in range(w):
            self.log[].append(10 + Int(x[i]))
        return x


def main() raises:
    var log = ArcPointer(List[Int]())
    var rule = _Rule(AtLeast(Int32(0)), Observe(log.copy()))
    var selected = _select(Readings(log.copy()), rule^)
    comptime assert not conforms_to(type_of(selected), Copyable)
    assert_equal(len(selected), 6)
    assert_equal(Bool(selected.at(-1)), False)
    assert_equal(Bool(selected.at(6)), False)
    assert_equal(len(log[]), 0)
    var matches = compact(selected^._cursor())
    assert_equal(len(log[]), 0)
    assert_equal(collect_list(take(matches^, 2)), [0, 1])
    # No projection on rejection, no speculative read after the second
    # match, and exactly one release of the unfinished source.
    assert_equal(log[], [0, 1, 2, 10, 3, 11, -1])
