"""Bind total lane operations to ordinary fixed-width callers and views."""

from std.builtin.rebind import rebind_var
from fp.callables.protocols import Unary
from ._lanes import _LaneOp
from ._sources import _IndexedView
from ._views import _Pointwise
from ._properties import _FactInteger, _IntFacts
from ._view_facts import _facts


struct _AtWidth[F: _LaneOp, w: SIMDLength](Unary, Copyable):
    """Fix the width for a shared native call. Only total operations stand alone.

    Unary fixes the input and result types when stored. A selection can still call
    the underlying operation at different widths or under a guard.
    """
    comptime Arg = SIMD[Self.F.Input, Self.w]
    comptime Out = SIMD[Self.F.Output, Self.w]
    var op: Self.F

    # Mojo 1.3 resolves the view alias before it can use _map_lanes' where
    # clause. Require totality when constructing the stage itself.
    def __init__(out self, var op: Self.F) where Self.F.Total:
        self.op = op^

    @inline(.always)
    def call(self, var arg: Self.Arg) -> Self.Out:
        return self.op(arg)


@inline(.always)
def _lane_one[A: Movable & Deinitable, F: _LaneOp](
    stage: _AtWidth[F, 1], var x: A,
) -> Scalar[F.Output]:
    return stage.call(rebind_var[Scalar[F.Input]](x^))


def _lane_facts[V: _IndexedView, F: _LaneOp](
    source: V, stage: _AtWidth[F, 1],
) -> _IntFacts:
    # A missing integer proof must never prevent evaluating a native value.
    comptime if _FactInteger[V.Element] and _FactInteger[Scalar[F.Output]]:
        return stage.op._transfer(_facts(source))
    else:
        return _IntFacts.unknown()


comptime _LaneMap[V: _IndexedView, F: _LaneOp] = _Pointwise[
    V, Scalar[F.Output], _AtWidth[F, 1], _lane_one[V.Element, F], _lane_facts[V, F]
]


def _map_lanes[V: _IndexedView, F: _LaneOp](
    var source: V, var op: F
) -> _LaneMap[V, F] where F.Total and V.Element == Scalar[F.Input]:
    return _LaneMap[V, F](source^, _AtWidth[F, 1](op^))
