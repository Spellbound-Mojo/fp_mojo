"""Indexed count execution shared by host queries and device clients."""

from fp.control.loops import while_loop
from ._count_plan import _CountChoices, _CountMethod
from ._count_policy import _preferred_count_method
from ._sources import _IndexedView
from ._properties import _FactInteger, _HasIntFacts, _IntTest
from ._selection_plan import _Membership
from ._view_facts import _int_at


def _edge[after: Bool, V: _IndexedView](
    view: V, key: Int, descending: Bool, low: Int
) -> Int:
    # Find either edge of a contiguous matching range. Do not negate keys or
    # form key + 1, which would lose one of the native Int endpoints.
    comptime Bounds = Tuple[Int, Int]

    def open_interval(bounds: Bounds) -> Bool:
        return bounds[0] < bounds[1]

    def narrow(var bounds: Bounds) {imm view, imm key, imm descending} -> Bounds:
        var (first, last) = bounds^
        var mid = first + (last - first) // 2
        var x = _int_at(view, mid)
        var before = x > key if descending else x < key
        if before or (after and x == key):
            return (mid + 1, last)
        return (first, mid)

    return while_loop(open_interval, narrow, (low, len(view)))[0]


def _ordered_count[V: _IndexedView](
    view: V, test: _IntTest, descending: Bool, unique: Bool
) -> Int:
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


def _unique_count[V: _IndexedView](view: V, key: Int) -> Int:
    # A unique hit settles the answer. Keep the search on the indexed
    # domain so it needs neither an owned cursor nor the pull driver.
    var n = len(view)

    def missing(i: Int) {imm view, imm key, imm n} -> Bool:
        return i < n and _int_at(view, i) != key

    def advance(var i: Int) -> Int:
        return i + 1

    return Int(while_loop(missing, advance, 0) < n)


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


@inline(.always)
def _count_indexed_or[
    V: _IndexedView, C: Movable & Deinitable, fallback: def(C) thin -> Int,
](view: V, plan: _Membership, context: C) -> Int:
    var choices = _CountChoices(plan, _FactInteger[V.Element] and conforms_to(V, _HasIntFacts))
    var indexed = _indexed_count(view, plan, _preferred_count_method(choices, len(view)))
    if indexed:
        return indexed.value()
    return fallback(context)
