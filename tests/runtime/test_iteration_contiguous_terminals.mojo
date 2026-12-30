"""Compare pure pack queries with ordered consumption of the same window."""

from std.iter import next
from std.testing import assert_equal, assert_true
from fp.iteration import all as all_of, any as any_of, count, count_where, find, sum_by
from fp.iteration._sources import _SpanCursor
from fp.iteration._masked import _packed
from fp.iteration._lanes import _Less
from fp.iteration._selection import _matching
from fp.iteration._selection_views import _select
from fp.iteration._views import _remaining_view


def windows(data: Span[Int32, _], upper: Int32) raises:
    def below(x: Int32) {imm upper} -> Bool:
        return x < upper

    def weight(var x: Int32) {imm upper} -> Int64:
        return Int64(x) if x < upper else Int64(0)

    for start in range(1, len(data)):
        for stop in range(start, len(data) + 1):
            var source = _SpanCursor(data)
            assert_equal(next(source), data[0])
            var tail = source^._drop(start - 1)._take(stop - start)
            var selected = _packed[8](_select(_remaining_view(tail^), _matching(_Less(upper))))
            var items = data[start:stop]
            assert_equal(selected.positions.source.items.unsafe_ptr(), items.unsafe_ptr())
            assert_equal(len(selected.positions), count(_SpanCursor(items)))
            assert_equal(selected.find(), find(_SpanCursor(items), below))
            assert_equal(selected.any(), any_of(_SpanCursor(items), below))
            assert_equal(selected.all(), all_of(_SpanCursor(items), below))
            assert_equal(selected.count(), count_where(_SpanCursor(items), below))
            assert_equal(selected.total(), sum_by(_SpanCursor(items), weight))


def callbacks() raises:
    var data: List[Int32] = [-1, 8, 4, 2, 1, 99]
    var seen = List[Int]()

    def below(x: Int32) raises Int {ref seen} -> Bool:
        seen.append(Int(x))
        if x == 1:
            raise 73
        return x < 3

    var items = Span(data)[1:5]
    assert_equal(find(_SpanCursor(items), below), Optional(Int32(2)))
    assert_equal(seen, [8, 4, 2])
    seen.clear()
    assert_true(any_of(_SpanCursor(items), below))
    assert_equal(seen, [8, 4, 2])
    seen.clear()
    assert_true(not all_of(_SpanCursor(items), below))
    assert_equal(seen, [8])
    seen.clear()
    var failed = False
    try:
        _ = count_where(_SpanCursor(items), below)
    except err:
        comptime assert type_of(err) == Int
        assert_equal(err, 73)
        failed = True
    assert_true(failed)
    assert_equal(seen, [8, 4, 2, 1])
    seen.clear()

    def interrupt(x: Int32) raises StopIteration {ref seen} -> Bool:
        seen.append(Int(x))
        if x == 4:
            raise StopIteration()
        return x < 3

    failed = False
    try:
        _ = find(_SpanCursor(items), interrupt)
    except err:
        comptime assert type_of(err) == StopIteration
        failed = True
    assert_true(failed)
    assert_equal(seen, [8, 4])


def main() raises:
    # Force first successes and first failures on either side of a pack boundary.
    var data: List[Int32] = [-9, 4, 5, 6, 7, 8, 9, 10, 11, -1, -2, -3, -4,
                             -5, -6, -7, -8, 0, 3, 5, -9]
    for bound in [-10, 0, 3, 12]:
        windows(Span(data), Int32(bound))
    callbacks()
