"""Consumers that require an independently readable domain."""

from std.builtin.rebind import rebind_var
from fp._internal.loops import _indexed
from fp.algebra.protocols import Monoid
from ._sources import _IndexedView


@inline(.always)
def _combine_at[M: Monoid, V: _IndexedView](
    var acc: M.Value, index: Int, view: V
) raises M.Error -> M.Value:
    # The counted loop covers this exact view. Each read produces one owned item.
    comptime assert V.Element == M.Value
    return M.combine(acc^, rebind_var[M.Value](view._read(index)))


def _indexed_combine[M: Monoid, V: _IndexedView](
    view: V
) raises M.Error -> M.Value where V.Element == M.Value:
    """Fold an independent view in order. A mapped view supplies the projection."""
    var acc = M.empty()
    return _indexed[M.Value, V, M.Error, _combine_at[M, V], 1](0, len(view), view, acc^)
