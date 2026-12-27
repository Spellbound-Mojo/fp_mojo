"""Bind typed element rules to the canonical pointwise view."""

from std.builtin.rebind import rebind_var
from ._sources import _IndexedView
from ._views import _Pointwise
from ._selection import _SelectionRule
from ._lane_views import _LaneMap, _map_lanes


@inline(.always)
def _select_one[A: Movable & Deinitable, B: Movable & Deinitable, R: _SelectionRule](
    rule: R, var x: A
) -> Optional[B]:
    # Keep native input and output types in the thin function signature.
    # Mojo 1.3 cannot infer R through an associated return dtype here.
    # The checked constructor proves both exact equalities; no conversion.
    var value = rebind_var[Scalar[R.Input]](x^)
    return rebind_var[Optional[B]](rule.selected(value))


comptime _Selection[
    V: _IndexedView, R: _SelectionRule, T: Movable & Deinitable = Scalar[R.Output],
] = (
    _Pointwise[V, Optional[T], R, _select_one[V.Element, T, R]]
)


def _select[V: _IndexedView, R: _SelectionRule](
    var source: V, var rule: R
) -> _Selection[V, R] where V.Element == Scalar[R.Input]:
    """One optional result per input position. Only compact discards positions."""
    return _Selection[V, R](source^, rule^)
