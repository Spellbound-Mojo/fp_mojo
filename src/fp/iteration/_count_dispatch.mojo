"""Dispatch unresolved counts through a typed strategy continuation."""

from ._selection_plan import _Membership


@inline(.always)
def _count_known_or[
    C: Movable & Deinitable, otherwise: def(C, _Membership) thin -> Int,
](context: C, plan: _Membership) -> Int:
    var known = plan.count()
    if known:
        return known.value()
    return otherwise(context, plan)
