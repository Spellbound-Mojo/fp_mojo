"""Borrowed equality counting with native scalar or contiguous traversal."""

from std.memory import ImmPointer
from fp.iteration._count_dispatch import _count_known_or
from fp.iteration._indexed_count import _count_indexed_or
from fp.iteration._pack_policy import _use_packs
from fp.iteration._packs import _pack_width
from fp.iteration._rank import _count_matches
from fp.iteration._lanes import _Equal
from fp.iteration._selection import _SelectionRule, _matching
from fp.iteration._sources import _IndexedView
from fp.iteration._properties import _FactInteger, _ScalarDType, _as_int
from fp.iteration._selection_plan import _Membership
from fp.iteration._view_facts import _facts


@inline(.always)
def _linear_count[V: _IndexedView, R: _SelectionRule, o: ImmOrigin](
    operands: Tuple[ImmPointer[V, o], R],
) -> Int:
    ref view = operands[0][]
    comptime width = _pack_width[V, R.Input]()
    if _use_packs[R.Input, width](view):
        return _count_matches[width](view, operands[1])
    return _count_matches[1](view, operands[1])


@inline(.always)
def _count_inputs[V: _IndexedView, R: _SelectionRule, o: ImmOrigin](
    operands: Tuple[ImmPointer[V, o], R], plan: _Membership,
) -> Int:
    return _count_indexed_or[V, type_of(operands), _linear_count[V, R, o]](
        operands[0][], plan, operands
    )


def _count_equal[V: _IndexedView](view: V, key: Int) -> Int:
    """Count a representable key while preserving the original view's capabilities."""
    comptime assert _FactInteger[V.Element]
    comptime Item = Scalar[_ScalarDType[V.Element]]
    if key < _as_int(Item.min) or key > _as_int(Item.max):
        return 0
    var rule = _matching(_Equal(Item(key)))
    var plan = _Membership.for_rule(len(view), rule, _facts(view))
    comptime Rule = type_of(rule)
    # The query owns its rule and borrows the original source through its native
    # origin. Passing this tuple to a thin continuation requires no source copy.
    var operands = (ImmPointer(to=view), rule^)
    return _count_known_or[type_of(operands), _count_inputs[V, Rule, origin_of(view)]](
        operands, plan
    )
