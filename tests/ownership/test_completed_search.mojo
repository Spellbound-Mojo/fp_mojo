"""A completed search keeps its first value and drops later items exactly once."""

from fp.iteration._accumulation import _FirstPresent, _RetainOptional
from std.memory import ArcPointer
from std.testing import assert_equal, assert_true


@fieldwise_init
struct Payload(Movable):
    var value: Int
    var drops: ArcPointer[Int]

    def __deinit__(deinit self):
        self.drops[] += 1


def check(drops: ArcPointer[Int]) raises:
    comptime First = _FirstPresent[Payload]
    var acc = First.combine(First.start(), Payload(42, drops))
    assert_true(not First.live(acc))
    acc = First.combine(acc^, None)
    assert_true(Bool(acc))
    acc = First.combine(acc^, Payload(8, drops))
    assert_equal(drops[], 1)
    assert_equal(acc.value().value, 42)
    comptime Last = _RetainOptional[Payload, False]
    acc = Last.combine(acc^, Payload(9, drops))
    assert_equal(drops[], 2)
    assert_equal(acc.value().value, 9)


def main() raises:
    var drops = ArcPointer(0)
    check(drops)
    assert_equal(drops[], 3)
