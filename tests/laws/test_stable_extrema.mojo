"""Adjacent segments may regroup but equal keys must never swap positions."""

from std.testing import assert_equal
from fp.algebra import OptionalMonoid, ProductMonoid
from fp.algebra._accumulation import _KeyedExtremum


comptime Min = OptionalMonoid[_KeyedExtremum[Int, Int, True]]
comptime Max = OptionalMonoid[_KeyedExtremum[Int, Int, False]]
comptime Both = ProductMonoid[Min, Max]


def item(position: Int, key: Int) -> Both.Value:
    var hit = Optional((position, key))
    return (hit.copy(), hit^)


def main() raises:
    for a in range(-2, 3):
        for b in range(-2, 3):
            for c in range(-2, 3):
                # Deliberately non-monotone payloads distinguish encounter
                # order from using the numerically smallest payload as a tie break.
                var x = item(7, a)
                var y = item(4, b)
                var z = item(1, c)
                assert_equal(Both.combine(Both.empty(), x.copy()), x)
                assert_equal(Both.combine(x.copy(), Both.empty()), x)
                var left = Both.combine(Both.combine(x.copy(), y.copy()), z.copy())
                var right = Both.combine(x^, Both.combine(y^, z^))
                assert_equal(left, right)
                var low = min(a, min(b, c))
                var high = max(a, max(b, c))
                assert_equal(left[0].value(), (7 if low == a else (4 if low == b else 1), low))
                assert_equal(left[1].value(), (7 if high == a else (4 if high == b else 1), high))
