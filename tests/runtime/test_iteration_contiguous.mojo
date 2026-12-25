"""Contiguous run counting preserves the stream's current position and lookahead."""

from std.iter import next
from std.testing import assert_equal, assert_true
from algebra_support.alignment import i4_done
from fp.iteration import collect_list, iterated, run_lengths
from fp.iteration._sources import _ContiguousCursor, _SpanCursor
from fp.iteration._advance import _remaining_count
from fp.iteration._contiguous import _contiguous_runs
from fp.iteration._terminal import _drive


def check[w: SIMDLength, adaptive: Bool = False](items: Span[Int, _], skip: Int) raises:
    var source = _SpanCursor(items)
    assert_true(source._advance(skip))
    var baseline = run_lengths(_SpanCursor(items[skip:]))
    var runs = _contiguous_runs[w, adaptive=adaptive](source^)
    var advanced = skip
    while advanced < len(items):
        var expected = next(baseline)
        assert_equal(next(runs), expected)
        advanced += expected[1]
        # The shared reducer owns exactly one additional key between runs.
        var unread = len(items) - min(advanced + 1, len(items))
        assert_equal(_remaining_count(runs.source.source), Optional(unread))
    assert_equal(advanced, len(items))
    i4_done(runs)
    assert_equal(_remaining_count(runs), Optional(0))


def positions() raises:
    var data: List[Int] = [9, 5, 5, 2, 2, 2, 7]
    var cursor = _SpanCursor(Span(data))
    comptime assert conforms_to(type_of(cursor), _ContiguousCursor)
    assert_equal(next(cursor), 9)
    assert_true(cursor._advance(0))
    for invalid in [-1, 7, Int.max]:
        assert_true(not cursor._advance(invalid))
        assert_equal(_remaining_count(cursor), Optional(6))
        assert_equal(cursor._suffix()[0], 5)
    var runs = _contiguous_runs[4](cursor^)
    assert_equal(next(runs), (5, 2))
    assert_equal(collect_list(runs^), [(2, 3), (7, 1)])
    var empty = _SpanCursor(Span(data))
    assert_true(empty._advance(len(data)))
    assert_true(not empty._advance(1))
    i4_done(empty)
    var stream = iterated(_SpanCursor(Span(data))).filter(lambda x: x > 2)
    comptime assert not conforms_to(type_of(stream), _ContiguousCursor)
    assert_equal(stream^.run_lengths().to_list(), [(9, 1), (5, 2), (7, 1)])


def interrupted[adaptive: Bool]() raises:
    var values = List[Int](length=33, fill=8)
    values.append(7)
    values.append(7)
    values.append(3)
    var runs = _contiguous_runs[8, adaptive=adaptive](_SpanCursor(Span(values)))
    var seen = List[Int]()
    def stop(var pair: Tuple[Int, Int]) raises Int {ref seen} -> Bool:
        seen.append(pair[0])
        raise pair[1]
    var failed = False
    try:
        _ = _drive[Tuple[Int, Int], type_of(runs), Int, type_of(stop), True](runs, stop)
    except error:
        comptime assert type_of(error) == Int
        failed = True
        assert_equal(error, 33)
    assert_true(failed)
    assert_equal(seen, [8])
    assert_equal(_remaining_count(runs.source.source), Optional(2))
    assert_equal(next(runs), (7, 2))
    assert_equal(next(runs), (3, 1))
    i4_done(runs)


def probe_boundaries() raises:
    # A miss after key 0 schedules the next eight-lane check after key 33.
    var items = List[Int]()
    for i in range(34):
        items.append(i)
    for _ in range(24):
        items.append(33)
    for _ in range(12):
        items.append(34)
    items.append(35)
    var runs = _contiguous_runs[8, adaptive=True](_SpanCursor(Span(items)))
    for i in range(33):
        assert_equal(next(runs), (i, 1))
    # Key 33 is already buffered. Resume directly at a scheduled check.
    assert_equal(_remaining_count(runs.source.source), Optional(37))
    assert_equal(collect_list(runs^), [(33, 25), (34, 12), (35, 1)])

    # Check the weights as well as the final pairs. A scalar-only path
    # produces the same pairs but never batches the two continuations.
    var probe = _contiguous_runs[8, adaptive=True](_SpanCursor(Span(items)))
    for i in range(34):
        assert_equal(next(probe.source), (i, 1))
    assert_equal(next(probe.source), (33, 24))
    assert_equal(next(probe.source), (34, 1))
    assert_equal(next(probe.source), (34, 11))
    assert_equal(next(probe.source), (35, 1))
    i4_done(probe.source)
    for skip in range(len(items) + 1):
        check[4, True](Span(items), skip)
        check[8, True](Span(items), skip)


def main() raises:
    positions()
    interrupted[False]()
    interrupted[True]()
    probe_boundaries()
    for n in range(8):
        for bits in range(1 << n):
            var data = List[Int]()
            for i in range(n):
                data.append((bits >> i) & 1)
            for skip in range(n + 1):
                check[1](Span(data), skip)
                check[4](Span(data), skip)
                check[8](Span(data), skip)
                check[4, True](Span(data), skip)
                check[8, True](Span(data), skip)
    for n in range(1, 68):
        var extremes = List[Int](length=n, fill=Int.min)
        extremes.append(Int.max)
        for _ in range(17):
            extremes.append(-1)
        for skip in range(min(n, 9)):
            check[1](Span(extremes), skip)
            check[4](Span(extremes), skip)
            check[8](Span(extremes), skip)
            check[4, True](Span(extremes), skip)
            check[8, True](Span(extremes), skip)
