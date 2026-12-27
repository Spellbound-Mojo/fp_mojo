"""Both traversal policies own exactly the live prefix, including after spills."""

from fp.adt._stack import _SmallStack, _ExactStack, _PinnedStack
from std.memory import ArcPointer
from std.sys.info import align_of, size_of
from std.testing import assert_equal


struct Slot(Movable):
    var lanes: SIMD[DType.int64, 4]
    var drops: ArcPointer[Int]

    def __init__(out self, i: Int, drops: ArcPointer[Int]):
        self.lanes = SIMD[DType.int64, 4](i)
        self.drops = drops.copy()

    def __init__(out self, *, deinit move: Self):
        self.lanes = move.lanes
        self.drops = move.drops^

    def __deinit__(deinit self):
        self.drops[] += 1


def exercise[growing: Bool](
    mut stack: _PinnedStack[Slot, 2, growing], drops: ArcPointer[Int]
) raises:
    var initial = Int(stack._ptr)
    for i in range(70):
        stack.push(Slot(i, drops))
        assert_equal(Int(stack._ptr) % align_of[Slot](), 0)
        assert_equal(Int(stack.top().lanes[0]), i)
    comptime if not growing:
        assert_equal(Int(stack._ptr), initial)
    assert_equal(drops[], 0)
    assert_equal(Int(stack.pop().lanes[0]), 69)
    stack.drop()
    stack.shrink(3)
    assert_equal(drops[], 67)
    assert_equal(Int(stack.span_from(1)[0].lanes[0]), 1)


def check(drops: ArcPointer[Int]) raises:
    var small = _SmallStack[Slot, 2]()
    assert_equal(Int(small._ptr), Int(Pointer(to=small._inline)))
    exercise(small, drops)


def bounded(drops: ArcPointer[Int]) raises:
    var exact = _ExactStack[Slot, 2](70)
    assert_equal(exact._cap, 70)
    exercise(exact, drops)


def main() raises:
    var first = ArcPointer(0)
    check(first)
    assert_equal(first[], 70)
    var second = ArcPointer(0)
    bounded(second)
    assert_equal(second[], 70)
    var inline = _ExactStack[Slot, 2](2)
    assert_equal(Int(inline._ptr), Int(Pointer(to=inline._inline)))
    comptime assert size_of[NoneType]() == 0
    var zero = _SmallStack[NoneType, 0]()
    var fixed = _ExactStack[NoneType, 0](100)
    for _ in range(100):
        zero.push(None)
        fixed.push(None)
    assert_equal(len(zero), 100)
    assert_equal(len(fixed), 100)
    assert_equal(zero._cap, 0)
    assert_equal(fixed._cap, 0)
