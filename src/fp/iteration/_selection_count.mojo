"""Bind shared count policy and execution to a selection strategy's fallback."""

from ._queries import _SelectionStrategy
from ._indexed_count import _preferred_count
from ._selection_plan import _Membership
from ._selection_views import _Selection


@inline(.always)
def _selection_count[S: _SelectionStrategy](
    positions: _Selection[S.Source, S.Rule], plan: _Membership
) -> Int:
    # Keep the established indexed preference for both explicit batch widths
    # and automatic CPU queries. Only the fallback delegates to that strategy's
    # rank reduction; it never evaluates the selection's projection.
    var indexed = _preferred_count(positions.source, plan)
    if indexed:
        return indexed.value()
    # Every unit-weight partial sum is bounded by the input length.
    return Int(S.reduce[True](positions))
