"""Neighboring pairs, sparse heads, boundaries and resumable final emission."""

from std.iter import iter, next
from std.memory import ArcPointer
from std.testing import assert_equal, assert_true
from algebra_support.alignment import I4Source, i4_done
from fp.algebra import IntSumMonoid, StringMonoid
from fp.iteration import collect_list, iterated
from fp.iteration._advance import _remaining_count
from fp.iteration._segments import (
    _AdjacentView, _RunHeads, _adjacent, _reduce_runs, _run_lengths,
)
from fp.iteration._views import _IntSpan, _MapView
from fp.iteration._terminal import _drive


def edge(a: Int, b: Int) -> Int:
    return 10 * a + b


def counted(var x: Int) -> Tuple[Int, Int]:
    return (x, 1)


def check(items: List[Int]) raises:
    var n = len(items)
    var edges = List[Int]()
    var groups = List[Tuple[Int, Int]]()
    var sparse = List[Optional[Tuple[Int, Int]]]()
    var i = 0
    while i < n:
        var start = i
        i += 1
        while i < n and items[i] == items[start]:
            i += 1
        groups.append((items[start], i - start))
        sparse.append(Optional((items[start], i - start)))
        for _ in range(start + 1, i):
            sparse.append(None)
    for j in range(1, n):
        edges.append(edge(items[j - 1], items[j]))
    var source = _IntSpan(Span(items))
    var view = _AdjacentView[type_of(source), Int, edge](source^)
    assert_equal(len(view), len(edges))
    assert_true(not view.at(-1) and not view.at(len(view)))
    assert_equal(collect_list(view^._cursor()), edges)
    var keys = _IntSpan(Span(items))
    var units = _MapView[type_of(keys), Tuple[Int, Int], counted](keys^)
    var heads = _RunHeads[Int, IntSumMonoid, type_of(units)](units^)
    assert_equal(collect_list(heads^._cursor()), sparse)
    assert_equal(collect_list(_run_lengths[Int](items.copy())), groups)
    var pairs = _adjacent[Int, Int, edge](items.copy())
    assert_equal(_remaining_count(pairs), Optional(len(edges)))
    for j in range(len(edges)):
        assert_equal(next(pairs), edges[j])
        assert_equal(_remaining_count(pairs), Optional(len(edges) - 1 - j))
    i4_done(pairs)
    var runs = _run_lengths[Int](items.copy())
    if n < 2:
        assert_equal(_remaining_count(runs), Optional(n))
    else:
        assert_true(not _remaining_count(runs))
    for j in range(len(groups)):
        assert_equal(next(runs), groups[j])
    i4_done(runs)
    assert_equal(_remaining_count(runs), Optional(0))


def halves(var x: Int) -> Int:
    return x // 2


def resume() raises:
    var pulls = ArcPointer(List[Int]())
    var drops = ArcPointer(0)
    var input = I4Source(1, 6, 0, pulls.copy(), drops.copy())
    var runs = _run_lengths[Int](iterated(input^).map(halves))
    assert_equal(len(pulls[]), 0)
    assert_equal(next(runs), (0, 1))
    assert_equal(pulls[], [1, 2])
    var visits = 0
    def fail(var pair: Tuple[Int, Int]) raises Int {ref visits} -> Bool:
        visits += 1
        raise pair[1]
    var stop = fail
    var caught = False
    try:
        _ = _drive[Tuple[Int, Int], type_of(runs), Int, type_of(stop), True](runs, stop)
    except error:
        comptime assert type_of(error) == Int
        caught = True
        assert_equal(error, 2)
    assert_true(caught)
    assert_equal(visits, 1)
    assert_equal(pulls[], [1, 2, 3, 4])
    # The first item of the next run was already pulled and must survive the error.
    assert_equal(next(runs), (2, 2))
    i4_done(runs)
    assert_equal(pulls[], [1, 2, 3, 4, 5, 6])
    _ = runs^
    assert_equal(drops[], 1)

    # On normal exhaustion the final item is retired before calling emit.
    var last = _run_lengths[Int](range(1))
    caught = False
    try:
        _ = _drive[Tuple[Int, Int], type_of(last), Int, type_of(stop), True](last, stop)
    except error:
        caught = True
        assert_equal(error, 1)
    assert_true(caught)
    assert_equal(visits, 2)
    i4_done(last)
    assert_equal(_remaining_count(last), Optional(0))

    var part = iter(List[Int]([2, 3, 4, 5, 6]))
    assert_equal(next(part), 2)
    var pairs = _adjacent[Int, Int, edge](part^)
    assert_equal(next(pairs), 34)
    assert_equal(collect_list(pairs^), [45, 56])


def main() raises:
    for n in range(8):
        for bits in range(1 << n):
            var keys = List[Int]()
            for i in range(n):
                keys.append((bits >> i) & 1)
            check(keys)
    resume()
    var words: List[Tuple[Int, String]] = [(2, "a"), (2, "b"), (1, "c"), (2, "d")]
    var result = collect_list(_reduce_runs[Int, StringMonoid](words^))
    assert_equal(result, List[Tuple[Int, String]]([(2, "ab"), (1, "c"), (2, "d")]))
    def before_three(x: Int) -> Bool:
        return x < 3
    var prefix = iterated(range(20)).map(halves).take_while(before_three)
    assert_equal(collect_list(_run_lengths[Int](prefix^)), [(0, 2), (1, 2), (2, 2)])
