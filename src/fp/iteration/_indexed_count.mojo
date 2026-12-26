"""Indexed count execution shared by host queries and device clients."""

from ._accumulation import _CountAccepted
from ._count_plan import _CountChoices, _CountMethod
from ._sources import _IndexedView
from ._properties import _FactInteger, _HasIntFacts, _IntTest
from ._selection_plan import _Membership
from ._view_facts import _facts, _int_at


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


def _unique_count[V: _IndexedView](view: V, key: Int) -> Int where _FactInteger[V.Element]:
    for i in range(len(view)):
        if _int_at(view, i) == key:
            return 1
    return 0


@inline(.always)
def _indexed_count[V: _IndexedView](
    view: V, plan: _Membership, method: _CountMethod
) -> Optional[Int]:
    """Execute an eligible indexed method; linear leaves traversal to the caller.

    The membership facts and length must describe this exact view. This
    executor performs neither constant proofs nor cost-based method selection.
    """
    comptime eligible = _FactInteger[V.Element] and conforms_to(V, _HasIntFacts)
    debug_assert(_CountChoices(plan, eligible).allows(method))
    comptime if eligible:
        if method != .linear:
            ref test = plan.test.value()
            var inside = 0
            match method:
                case .ordered:
                    inside = _ordered_count(
                        view, test, plan.facts.order == .descending, plan.facts.unique
                    )
                case .unique:
                    inside = _unique_count(view, test.lower)
                case .linear:
                    pass
            return Optional(len(view) - inside if test.negated else inside)
    return None


def _count_equal[V: _IndexedView](view: V, key: Int) -> Int where _FactInteger[V.Element]:
    """Count an integer in a stable view without invoking a user predicate."""
    var plan = _Membership(len(view), _facts(view), Optional(_IntTest.equal(key)))
    var known = plan.count()
    if known:
        return known.value()
    var choices = _CountChoices(plan, conforms_to(V, _HasIntFacts))
    var indexed = _indexed_count(view, plan, choices.preferred(len(view)))
    if indexed:
        return indexed.value()
    var total = _CountAccepted.start()
    for i in range(len(view)):
        total = _CountAccepted.combine(total, _int_at(view, i) == key)
    return total
