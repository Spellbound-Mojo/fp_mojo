"""Neighboring pairs, sparse heads, boundaries and resumable final emission."""

from std.iter import iter, next, peekable
from std.memory import ArcPointer
from std.testing import assert_equal, assert_true
from algebra_support.alignment import I4Source, i4_done
from fp.algebra import IntSumMonoid, StringMonoid
from fp.algebra._segmented import _Segmented
from fp.iteration import collect_list, iterated, run_lengths
from fp.iteration._sources import _SpanView
from fp.iteration._advance import _remaining_count
from fp.iteration.runs import _reduce_runs
from fp.iteration._segments import _AdjacentView, _Flagged, _RunHeads, _adjacent
from fp.iteration._views import _MapView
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
    var source = _SpanView(Span(items))
    var view = _AdjacentView[type_of(source), Int, edge](source^)
    assert_equal(len(view), len(edges))
    assert_true(not view.at(-1) and not view.at(len(view)))
    assert_equal(collect_list(view^._cursor()), edges)
    var keys = _SpanView(Span(items))
    var units = _MapView[type_of(keys), Tuple[Int, Int], counted](keys^)
    var flags = _Flagged[type_of(units), Int, IntSumMonoid](units.copy())
    comptime Counts = _Segmented[IntSumMonoid]
    var summary = Counts.empty()
    assert_equal(summary, (False, 0))
    var streak = 0
    for j in range(n):
        var head = j == 0 or items[j] != items[j - 1]
        streak = 1 if head else streak + 1
        assert_equal(flags[j], (head, 1))
        summary = Counts.combine(summary^, flags[j])
        assert_equal(summary, (True, streak))
    var heads = _RunHeads[Int, IntSumMonoid, type_of(units)](units^)
    assert_equal(collect_list(heads^._cursor()), sparse)
    assert_equal(collect_list(run_lengths(items.copy())), groups)
    assert_equal(iterated(items.copy()).run_lengths().to_list(), groups)
    var pairs = _adjacent[Int, Int, edge](items.copy())
    assert_equal(_remaining_count(pairs), Optional(len(edges)))
    for j in range(len(edges)):
        assert_equal(next(pairs), edges[j])
        assert_equal(_remaining_count(pairs), Optional(len(edges) - 1 - j))
    i4_done(pairs)
    var runs = run_lengths(items.copy())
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
    var runs = run_lengths(iterated(input^).map(halves))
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
    var last = run_lengths(range(1))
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


def boundaries() raises:
    var pulls = ArcPointer(List[Int]())
    var drops = ArcPointer(0)
    var source = I4Source(2, 9, 0, pulls.copy(), drops.copy())
    # The native wrapper has already fetched 2. Peek again without consuming it.
    var stream = peekable(iterated(source^))
    assert_equal(stream.peek().value()[], 2)
    assert_equal(stream.peek().value()[], 2)
    assert_equal(pulls[], [2])
    var counts = iterated(stream^).map(halves).run_lengths()
    assert_equal(pulls[], [2])
    assert_equal(next(counts), (1, 2))
    assert_equal(pulls[], [2, 3, 4])
    assert_equal(counts^.take(1).to_list(), [(2, 2)])
    assert_equal(pulls[], [2, 3, 4, 5, 6])
    assert_equal(drops[], 1)

    # A filter can consume several upstream candidates for one boundary item.
    var input = I4Source(1, 10, 0, pulls.copy(), drops.copy())
    pulls[].clear()
    var filtered = iterated(input^).filter(lambda x: x % 3 == 0)
    var one = filtered^.run_lengths().take(1).to_list()
    assert_equal(one, [(3, 1)])
    assert_equal(pulls[], [1, 2, 3, 4, 5, 6])
    assert_equal(drops[], 2)

    var raw = iter(List[Int]([4, 4, 4, 2]))
    assert_equal(next(raw), 4)
    assert_equal(collect_list(run_lengths(raw^)), [(4, 2), (2, 1)])


def main() raises:
    boundaries()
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
    assert_equal(collect_list(run_lengths(prefix^)), [(0, 2), (1, 2), (2, 2)])
