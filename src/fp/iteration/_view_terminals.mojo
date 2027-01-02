"""Consumers that require an independently readable domain."""

from std.builtin.rebind import rebind_var
from fp._internal.loops import _indexed
from fp.algebra.protocols import Monoid
from ._sources import _IndexedView
from ._properties import _ScalarDType
from ._packs import _load


@inline(.always)
def _combine_at[M: Monoid, V: _IndexedView](
    var acc: M.Value, index: Int, view: V
) raises M.Error -> M.Value:
    # The counted loop covers this exact view. Each read produces one owned item.
    comptime assert V.Element == M.Value
    return M.combine(acc^, rebind_var[M.Value](view._read(index)))


def _indexed_combine[M: Monoid, V: _IndexedView, w: SIMDLength = 1](
    view: V
) raises M.Error -> M.Value where V.Element == M.Value:
    """Fold an independent view in order. A mapped view supplies the projection."""
    var acc = M.empty()
    var first = 0
    comptime if w > 1:
        # Pack only the independent reads. The monoid still sees exactly
        # the original left fold, including the order within every pack.
        comptime assert M.Error == Never
        first = len(view) - len(view) % w

        @inline(.always)
        def combine_pack(var carry: M.Value, pack: Int, source: V) raises M.Error -> M.Value:
            comptime assert M.Error == Never
            var values = _load[w, V, _ScalarDType[V.Element]](source, pack * w)
            comptime for lane in range(w):
                carry = M.combine(carry^, rebind_var[M.Value](values[lane]))
            return carry^

        acc = _indexed[M.Value, V, M.Error, combine_pack, 1](0, first // w, view, acc^)
    return _indexed[M.Value, V, M.Error, _combine_at[M, V], 1](first, len(view), view, acc^)
