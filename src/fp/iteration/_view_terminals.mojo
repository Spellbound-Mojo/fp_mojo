"""Consumers that require an independently readable domain."""

from std.builtin.rebind import rebind_var
from fp._internal.loops import _indexed
from fp.algebra.protocols import Monoid
from ._sources import _IndexedView
from ._properties import _FactInteger, _Order
from ._views import _facts, _int_at
from .terminals import _CountAccepted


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


def _edge[after: Bool, V: _IndexedView](
    view: V, key: Int, descending: Bool, var low: Int
) -> Int where _FactInteger[V.Element]:
    # Find either edge of a contiguous equal range. Do not negate keys or
    # form key + 1, which would lose one of the native Int endpoints.
    var high = len(view)
    while low < high:
        var mid = low + (high - low) // 2
        var x = _int_at(view, mid)
        var before = x > key if descending else x < key
        if before or (after and x == key):
            low = mid + 1
        else:
            high = mid
    return low


def _count_equal[V: _IndexedView](view: V, key: Int) -> Int where _FactInteger[V.Element]:
    """Count an integer in a stable view without invoking a user predicate."""
    if len(view) == 0:
        return 0
    var proof = _facts(view)
    var uniform = proof.equal_to(key)
    if uniform:
        return len(view) if uniform.value() else 0
    if proof.order != .unknown:
        var descending = proof.order == .descending
        var first = _edge[False](view, key, descending, 0)
        if first == len(view) or _int_at(view, first) != key:
            return 0
        if proof.unique:
            return 1
        return _edge[True](view, key, descending, first + 1) - first
    var total = _CountAccepted.start()
    for i in range(len(view)):
        total = _CountAccepted.combine(total, _int_at(view, i) == key)
        if proof.unique and total:
            break
    return total
