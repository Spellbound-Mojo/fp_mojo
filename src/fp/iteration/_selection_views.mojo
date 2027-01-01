"""Bind typed element rules to the canonical pointwise view."""

from std.builtin.rebind import downcast, rebind_var
from fp.callables.protocols import Unary
from ._lanes import _MembershipTest, _Comparison, _HasTest
from ._properties import _FactInteger, _NativeScalar
from ._selection_plan import _Membership
from ._view_facts import _facts
from ._sources import _IndexedView
from ._views import _Pointwise
from ._selection import _SelectionRule


def _membership[V: _IndexedView, R: _MembershipTest](view: V, rule: R) -> _Membership:
    comptime assert V.Element == Scalar[R.Input]
    return _Membership.for_rule(len(view), rule, _facts(view))


# Only test the predicate. Its projection cannot affect membership and
# need not be encoded, copied or evaluated to prove a count.
comptime _CanProve[V: _IndexedView, P: Unary] = (
    _FactInteger[V.Element] and _NativeScalar[V.Element] and _HasTest[P]
)


def _known_count[V: _IndexedView, P: Unary & Copyable](view: V, predicate: P) -> Optional[Int]:
    if not len(view):
        return Optional(0)
    comptime if _CanProve[V, P]:
        return _membership(view, rebind[downcast[P, _Comparison]](predicate)).count()
    else:
        return None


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
