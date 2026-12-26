"""Bind shared count policy and execution to a selection strategy's fallback."""

from ._queries import _SelectionStrategy
from ._count_plan import _CountChoices
from ._indexed_count import _indexed_count
from ._properties import _FactInteger, _HasIntFacts
from ._selection_plan import _Membership
from ._selection_views import _Selection


@inline(.always)
def _selection_count[S: _SelectionStrategy](
    positions: _Selection[S.Source, S.Rule], plan: _Membership
) -> Int:
    # Keep the established indexed preference for both explicit batch widths
    # and automatic CPU queries. Only the fallback delegates to that strategy's
    # rank reduction; it never evaluates the selection's projection.
    var choices = _CountChoices(
        plan, _FactInteger[S.Source.Element] and conforms_to(S.Source, _HasIntFacts)
    )
    var indexed = _indexed_count(positions.source, plan, choices.preferred(len(positions)))
    if indexed:
        return indexed.value()
    # Every unit-weight partial sum is bounded by the input length.
    return Int(S.reduce[True](positions))
