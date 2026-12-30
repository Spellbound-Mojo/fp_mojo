"""Contiguous adapters retain exactly the requested part of the unread borrow."""

from std.collections import Array
from std.iter import next
from std.testing import assert_equal, assert_true
from algebra_support.alignment import i4_done
from fp.iteration import collect_list, iterated, run_lengths
from fp.iteration._sources import _ContiguousCursor, _SpanCursor, _SpanView
from fp.iteration._advance import _remaining_count
from fp.iteration._contiguous import _contiguous_runs
from fp.iteration._masked import _packed
from fp.iteration._lanes import _Less
from fp.iteration._selection import _matching
from fp.iteration._selection_views import _select


def middle[I: _ContiguousCursor](var cursor: I) raises -> I:
    return cursor^._drop(1)._take(4)._slice(1, 3)


def native_inputs(anchor: Int) raises:
    var data: Array[Int32, 7] = [9, 8, 7, 2, 3, 5, 6]
    var source = _SpanCursor(data)
    assert_equal(next(source), Int32(9))
    var part = middle(source^)
    comptime assert type_of(part) == type_of(_SpanCursor(data))
    assert_equal(_remaining_count(part), Optional(2))
    assert_equal(part._suffix().unsafe_ptr(), Span(data)[3:5].unsafe_ptr())
    var positions = _select(_SpanView(part._suffix()), _matching(_Less(Int32(3))))
    assert_equal(_packed[4](positions^).total(), Int64(2))
    var selected: List[Int32] = [2, 3]
    assert_equal(collect_list(part^), selected)

    var values: List[Float64] = [1, 2, 3, 4, 5, 6]
    var first: List[Float64] = [3, 4]
    var shifted: List[Float64] = [4, 5]
    assert_equal(collect_list(middle(_SpanCursor(values))), first)
    assert_equal(collect_list(middle(_SpanCursor(Span(values)[1:]))), shifted)
    var empty = Array[Int, 0]()
    var none = _SpanCursor(empty)._drop(Int.max)._take(Int.min)._slice(0, 0)
    i4_done(none)

    var ptr = Pointer(to=anchor)
    var borrowed: Array[type_of(ptr), 2] = [ptr, ptr]
    var pointers = _SpanCursor(borrowed)._drop(1)
    var saved = next(pointers)
    comptime assert type_of(saved) == type_of(ptr)
    assert_equal(saved[], anchor)
    i4_done(pointers)


def windows() raises:
    var items: List[Int] = [4, 1, 1, 1, 2, 3, 3, 4]
    for skip in range(len(items) + 1):
        var tail = Span(items)[skip:]
        for count in [Int.min, -1, 0, 1, 3, len(tail), len(items) + 1, Int.max]:
            var take = _SpanCursor(items)
            var drop = _SpanCursor(items)
            assert_true(take._advance(skip) and drop._advance(skip))
            assert_equal(collect_list(take^._take(count)), iterated(_SpanCursor(tail)).take(count).to_list())
            assert_equal(collect_list(drop^._drop(count)), iterated(_SpanCursor(tail)).drop(count).to_list())
        for start in range(len(tail) + 1):
            for stop in range(start, len(tail) + 1):
                var source = _SpanCursor(items)
                assert_true(source._advance(skip))
                var part = source^._slice(start, stop)
                assert_equal(_remaining_count(part), Optional(stop - start))
                var runs = _contiguous_runs[8, adaptive=True](part^)
                var expected = run_lengths(_SpanCursor(tail[start:stop]))
                assert_equal(collect_list(runs^), collect_list(expected^))
    for start, stop in [(-1, 0), (1, 0), (0, 4), (0, Int.max), (Int.min, Int.max)]:
        var failed = False
        try:
            _ = _SpanCursor(items)._take(3)._slice(start, stop)
        except:
            failed = True
        assert_true(failed)

    # These adapters may execute user code or discard interior elements.
    var ordered = iterated(_SpanCursor(items)._drop(1))
    var mapped = ordered^.map(lambda (x) -> Int: x + 1)
    comptime assert not conforms_to(type_of(mapped), _ContiguousCursor)
    var filtered = mapped^.filter(lambda x: x > 2)
    comptime assert not conforms_to(type_of(filtered), _ContiguousCursor)
    assert_equal(filtered^.to_list(), [3, 4, 4, 5])


def main() raises:
    native_inputs(19)
    windows()
