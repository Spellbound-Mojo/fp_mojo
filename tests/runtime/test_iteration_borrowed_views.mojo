"""A borrowed domain and its cursor name exactly the same unread elements."""

from std.collections import Array
from std.iter import iter, next
from std.testing import assert_equal, assert_true
from fp.algebra import IntSumMonoid
from fp.iteration import collect_list, run_lengths
from fp.iteration._advance import _remaining_count
from support.contiguous import _contiguous_runs
from support.selection import _packed
from fp.iteration._lanes import AtLeast
from support.lanes import _Minimum
from fp.iteration._selection import _Rule
from fp.iteration._selection_views import _select
from fp.iteration._sources import _ContiguousCursor, _Cursor, _IndexedView, _SpanCursor, _SpanView
from fp.iteration._view_terminals import _indexed_combine
from fp.iteration._views import _slice
from support.views import _gather, _remaining_view, _reverse


def consume[V: _IndexedView](var view: V) -> _Cursor[V]:
    return view^._cursor()


def positions() raises:
    var data: List[Int] = [9, 4, 4, 1, 1, 1, 0, 7]
    var original = _SpanView(data)
    for start in range(len(data) + 1):
        for stop in range(start, len(data) + 1):
            var cursor = consume(original.copy())
            comptime assert type_of(cursor) == type_of(_SpanCursor(data))
            for i in range(start):
                assert_equal(next(cursor), data[i])
            var tail = _remaining_view(cursor^._take(stop - start))
            comptime assert type_of(tail) == type_of(original)
            assert_equal(len(tail), stop - start)
            assert_true(not tail.at(-1) and not tail.at(len(tail)))
            var expected = Span(data)[start:stop]
            assert_equal(tail.items.unsafe_ptr(), expected.unsafe_ptr())
            var total = 0
            for i in range(len(expected)):
                assert_equal(tail[i], expected[i])
                total += expected[i]
            assert_equal(_indexed_combine[IntSumMonoid](tail), total)
            var resumed = iter(tail^)
            comptime assert conforms_to(type_of(resumed), _ContiguousCursor)
            assert_equal(_remaining_count(resumed), Optional(len(expected)))
            var actual = _contiguous_runs[4](resumed^)
            assert_equal(collect_list(actual^), collect_list(run_lengths(_SpanCursor(expected))))
    assert_equal(collect_list(original^), data)


def transformed() raises:
    var data: Array[Int32, 7] = [80, 90, -2, 0, 3, 12, -1]
    var cursor = _SpanView(data)._cursor()
    assert_equal(next(cursor), Int32(80))
    var view = _remaining_view(cursor^._drop(1))
    var rule = _Rule(AtLeast(Int32(0)), _Minimum(Int32(7)))
    var selected = _packed[4](_select(view.copy(), rule^))
    assert_equal(selected.count(), 3)
    assert_equal(selected.total(), Int64(10))
    var indices: List[Int] = [3, 0, 3, 1]
    var gathered = _gather(view.copy(), Span(indices))
    var ordered = consume(gathered^)
    comptime assert not conforms_to(type_of(ordered), _ContiguousCursor)
    assert_equal(next(ordered), Int32(12))
    var reverse = _reverse(_remaining_view(ordered^))._cursor()
    comptime assert not conforms_to(type_of(reverse), _ContiguousCursor)
    var expected: List[Int32] = [0, 12, -2]
    assert_equal(collect_list(reverse^), expected)
    var strided = _slice(view^, 0, 5, 2)._cursor()
    comptime assert not conforms_to(type_of(strided), _ContiguousCursor)
    var alternate: List[Int32] = [-2, 3, -1]
    assert_equal(collect_list(strided^), alternate)


def origins(anchor: Int) raises:
    var pointer = Pointer(to=anchor)
    var data: Array[type_of(pointer), 2] = [pointer, pointer]
    var cursor = iter(_SpanView(Span(data)[1:]))
    var tail = _remaining_view(cursor^)
    var saved = tail[0]
    comptime assert type_of(saved) == type_of(pointer)
    assert_equal(saved[], anchor)


def main() raises:
    positions()
    transformed()
    origins(41)
