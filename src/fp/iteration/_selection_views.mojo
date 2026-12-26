"""Bind typed element rules to the canonical pointwise view."""

from std.builtin.rebind import rebind_var
from ._sources import _IndexedView
from ._views import _Pointwise
from ._selection import _LaneOp, _SelectionRule
from ._properties import _FactInteger, _IntFacts
from ._view_facts import _facts


@inline(.always)
def _lane_one[A: Movable & Deinitable, F: _LaneOp](op: F, var x: A) -> Scalar[F.Output]:
    return op(rebind_var[Scalar[F.Input]](x^))


def _lane_facts[V: _IndexedView, F: _LaneOp](source: V, op: F) -> _IntFacts:
    return op._transfer(_facts(source))


comptime _LaneMap[V: _IndexedView, F: _LaneOp] = _Pointwise[
    V, Scalar[F.Output], F, _lane_one[V.Element, F], _lane_facts[V, F]
]


def _map_lanes[V: _IndexedView, F: _LaneOp](
    var source: V, var op: F
) -> _LaneMap[V, F] where (
    F.Total and V.Element == Scalar[F.Input]
    and _FactInteger[V.Element] and _FactInteger[Scalar[F.Output]]
):
    """Bind evaluation and its proof together. Arbitrary maps forget all facts."""
    return _LaneMap[V, F](source^, op^)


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
