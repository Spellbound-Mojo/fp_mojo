"""Total predicates compose as selections, fixed-width callbacks and maps."""

from std.testing import assert_equal
from fp.iteration._lanes import (
    _AtLeast, _AtMost, _Equal, _Greater, _LaneOp, _Less, _Minimum, _Then, _Unequal,
)
from fp.iteration._lane_views import _AtWidth, _map_lanes
from fp.iteration._selection import _matching
from fp.iteration._sources import _SpanView


def check[P: _LaneOp](predicate: P, expected: List[Bool]) raises where (
    P.Total and P.Input == DType.int and P.Output == DType.bool
):
    var inputs = List[Scalar[P.Input]]()
    for i in range(5):
        inputs.append(Scalar[P.Input](i - 2))
    var view = _map_lanes(_SpanView(Span(inputs)), predicate.copy())
    var fixed = _AtWidth[P, 4](predicate.copy())
    var packed = fixed.call(SIMD[P.Input, 4](-2, -1, 0, 1))
    var rule = _matching(predicate.copy())
    for i in range(5):
        assert_equal(Bool(view[i]), expected[i])
        assert_equal(Bool(rule.matches(inputs[i])), expected[i])
        if i < 4:
            assert_equal(Bool(packed[i]), expected[i])


def main() raises:
    check(_Less(Int(0)), [True, True, False, False, False])
    check(_AtMost(Int(0)), [True, True, True, False, False])
    check(_Equal(Int(0)), [False, False, True, False, False])
    check(_Unequal(Int(0)), [True, True, False, True, True])
    check(_AtLeast(Int(0)), [False, False, True, True, True])
    check(_Greater(Int(0)), [False, False, False, True, True])
    check(_Then(_Minimum(Int(0)), _Equal(Int(0))), [False, False, True, True, True])
