"""Verify filter-then-project rules against hand-computed results at every tail."""

from std.testing import assert_equal, assert_true
from fp.iteration._sources import _SpanCursor
from support.selection import _packed
from fp.iteration._exact_addition import _ExactAddition
from support.views import _remaining_view
from fp.iteration._selection_views import _select
from fp.iteration._lanes import AtLeast, Above, _LaneOp
from support.lanes import _AtMost, _BitAnd, _Equal, _Less, _Maximum, _Minimum, _Then, _Unequal, _matching
from fp.iteration._selection import _Rule, _SelectionRule


@fieldwise_init
struct Toggle(_LaneOp):
    """A test-only projection with a runtime operand and no library support."""
    comptime Total = True
    comptime Input = DType.int32
    comptime Output = Self.Input
    var bits: Int32

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x ^ self.bits


def check[w: SIMDLength, R: _SelectionRule](
    rule: R, values: List[Scalar[R.Input]],
    keep: List[Bool], projected: List[Scalar[R.Output]],
) raises:
    # Repeat the pattern across pack boundaries and borrow from an odd offset.
    # The source values on both sides of the window are deliberately live.
    var data: List[Scalar[R.Input]] = [values[0]]
    for i in range(2 * w + 2):
        data.append(values[i % len(values)])
    for n in range(2 * w + 2):
        var cursor = _SpanCursor(data)._drop(1)._slice(0, n)
        var positions = _select(_remaining_view(cursor^), rule.copy())
        var view = _packed[w](positions.copy())
        var packed = List[Scalar[R.Output]](length=n + 2, fill=91)
        var prefix = List[Int64](length=n + 2, fill=92)
        var k = view.compact(packed)
        var last = view.scan(prefix)
        var first = Optional[Scalar[R.Output]]()
        var count = 0
        var total = Int64(0)
        for i in range(n):
            var j = i % len(values)
            var item = positions[i]
            assert_equal(Bool(item), keep[j])
            if keep[j]:
                assert_equal(item.value(), projected[j])
                if count == 0:
                    first = Optional(projected[j])
                assert_equal(packed[count], projected[j])
                count += 1
                total += Int64(projected[j])
            assert_equal(prefix[i], total)
        assert_equal(k, count)
        assert_equal(last, total)
        assert_equal(view.find(), first)
        assert_equal(view.any(), count != 0)
        assert_equal(view.all(), count == n)
        assert_equal(view.count(), count)
        assert_equal(view.total(), total)
        for i in range(count, len(packed)):
            assert_equal(packed[i], Scalar[R.Output](91))
        for i in range(n, len(prefix)):
            assert_equal(prefix[i], Int64(92))


def limit[dtype: DType](n: Int64) raises:
    _ExactAddition[dtype].check_length(n)
    var rejected = False
    try:
        _ExactAddition[dtype].check_length(n + 1)
    except:
        rejected = True
    assert_true(rejected)


def composition() raises:
    # Keep one set of operands across both widths. Capping 12 before
    # toggling gives 4. Toggling before the cap would give 7.
    var project = _Then(_Minimum(Int32(7)), Toggle(3))
    var values: List[Int32] = [-2, 0, 3, 12, -1]
    var expected: List[Int32] = [-3, 3, 0, 4, -4]
    var nonnegative = _Rule(AtLeast(Int32(0)), project.copy())
    var small = _Rule(_Less(Int32(4)), project.copy())
    for i in range(len(values)):
        assert_equal(project(values[i]), expected[i])
    check[1](nonnegative, values, [False, True, True, True, False], expected)
    check[8](nonnegative, values, [False, True, True, True, False], expected)
    check[4](small, values, [True, True, True, False, True], expected)

    # Move the projection into the predicate. Membership now depends on
    # the transformed value, while compaction still emits original inputs.
    var over = _Then(project^, Above(Int32(2)))
    check[4](_matching(over^), values,
             [False, True, False, True, False], values)

    # Same composition and input pattern as the device experiment.
    var bits = _Then(_Minimum(Int32(7)), _BitAnd(Int32(5)))
    check[8](_Rule(AtLeast(Int32(0)), bits^), [-2147483648, 0, 3, 2147483647, -1],
             [False, True, True, True, False], [0, 0, 1, 5, 5])


def main() raises:
    composition()
    # Equality accepts the zero used to initialize inactive lanes. A selected
    # zero is still a match, even if its contribution to the sum vanishes.
    check[8](_matching(_Equal(Int8(0))), [1, 0, -128, 127, 0],
             [False, True, False, False, True], [1, 0, -128, 127, 0])
    check[4](_Rule(_Unequal(UInt8(1)), _BitAnd(UInt8(3))), [4, 1, 255, 0, 2],
             [True, False, True, True, True], [0, 1, 3, 0, 2])
    check[16](_Rule(_AtMost(Int16(0)), _Maximum(Int16(-3))), [-32768, 0, 1, -2, 32767],
              [True, True, False, True, False], [-3, 0, 1, -2, 32767])
    check[4](_Rule(Above(UInt16(7)), _Minimum(UInt16(5))), [7, 65535, 8, 0, 9],
             [False, True, True, False, True], [5, 5, 5, 0, 5])
    check[8](_Rule(_Less(Int32(1)), _BitAnd(Int32(7))), [-1, 0, 5, -2147483648, 1],
             [True, True, False, True, False], [7, 0, 5, 0, 1])
    check[8](_matching(AtLeast(UInt32(0))), [4294967295, 2147483648, 0],
             [True, True, True], [4294967295, 2147483648, 0])
    check[1](_Rule(AtLeast(Int32(1)), _Minimum(Int32(0))), [1, 0, 2],
             [True, False, True], [0, 0, 0])
    # The device experiment repeats this pattern across warp boundaries.
    check[8](_Rule(AtLeast(Int32(0)), _Minimum(Int32(7))), [-2147483648, 0, 3, 2147483647, -1],
             [False, True, True, True, False], [-2147483648, 0, 3, 7, -1])
    limit[.int32](4294967296)
    limit[.uint32](2147483648)
