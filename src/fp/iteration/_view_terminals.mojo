"""Consumers that require an independently readable domain."""

from std.bit import count_leading_zeros
from std.builtin.rebind import rebind_var
from fp._internal.loops import _indexed
from fp.algebra.protocols import Monoid
from ._sources import _IndexedView
from ._properties import _FactInteger, _HasIntFacts, _IntTest
from ._selection_plan import _Membership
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
    # Find either edge of a contiguous matching range. Do not negate keys or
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


def _ordered_count[V: _IndexedView](
    view: V, test: _IntTest, descending: Bool, unique: Bool
) -> Int where _FactInteger[V.Element]:
    # Count the interval first. Its complement can have two disjoint runs.
    var start = test.upper if descending else test.lower
    var end = test.lower if descending else test.upper
    var first = 0
    if start != (Int.max if descending else Int.min):
        first = _edge[False](view, start, descending, 0)
    var last = len(view)
    if start == end:
        if first == last or _int_at(view, first) != start:
            return 0
        if unique:
            return 1
    if end != (Int.min if descending else Int.max):
        last = _edge[True](view, end, descending, first + Int(start == end))
    return last - first


@inline(.always)
def _planned_count[V: _IndexedView](view: V, plan: _Membership) -> Optional[Int]:
    """Resolve a count or retain the caller's original traversal."""
    var known = plan.count()
    if known:
        return known^
    comptime if _FactInteger[V.Element] and conforms_to(V, _HasIntFacts):
        if not plan.test:
            return None
        ref test = plan.test.value()
        var n = len(view)
        var inside = 0
        # Two edge searches and one equality check must beat a full pass
        # even in the worst case. Tiny views keep the native linear loop.
        var depth = 64 - Int(count_leading_zeros(UInt64(n)))
        if plan.facts.order != .unknown and n > 2 * depth + 1:
            inside = _ordered_count(view, test, plan.facts.order == .descending, plan.facts.unique)
        elif plan.facts.unique and test.lower == test.upper:
            for i in range(n):
                if _int_at(view, i) == test.lower:
                    inside = 1
                    break
        else:
            return None
        return Optional(n - inside if test.negated else inside)
    return None


def _count_equal[V: _IndexedView](view: V, key: Int) -> Int where _FactInteger[V.Element]:
    """Count an integer in a stable view without invoking a user predicate."""
    var plan = _Membership(len(view), _facts(view), Optional(_IntTest.equal(key)))
    var known = _planned_count(view, plan)
    if known:
        return known.value()
    var total = _CountAccepted.start()
    for i in range(len(view)):
        total = _CountAccepted.combine(total, _int_at(view, i) == key)
    return total
