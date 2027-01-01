"""Bind shared count policy and execution to a selection strategy's fallback."""

from ._queries import _SelectionStrategy
from ._indexed_count import _count_indexed_or
from ._selection_plan import _Membership
from ._selection_views import _Selection


@inline(.always)
def _selection_count[S: _SelectionStrategy](
    positions: _Selection[S.Source, S.Rule], plan: _Membership
) -> Int:
    return _count_indexed_or[S.Source, type_of(positions), S.linear](
        positions.source, plan, positions
    )
