"""Conservative facts and lossless integer reads from independent views."""

from std.builtin.rebind import downcast
from ._sources import _IndexedView
from ._properties import _FactInteger, _HasIntFacts, _IntFacts, _as_int


@inline(.always)
def _int_at[V: _IndexedView](view: V, index: Int) -> Int:
    # Preserve the native element at the view boundary. Only the
    # comparisons and proofs use its lossless native Int representation.
    return _as_int(view._read(index))


@inline(.always)
def _facts[V: _IndexedView](view: V) -> _IntFacts:
    # No data access or probing of arbitrary element callbacks.
    comptime if _FactInteger[V.Element] and conforms_to(V, _HasIntFacts):
        return rebind[downcast[V, _HasIntFacts]](view)._int_facts()
    else:
        return _IntFacts.unknown()
