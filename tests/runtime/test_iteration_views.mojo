"""Independent views preserve domains, duplicate reads, lifetimes and ownership."""

from std.iter import next
from std.memory import ArcPointer, OwnedPointer
from std.testing import assert_equal, assert_true
from fp.iteration import collect_list
from fp.iteration._sources import _IndexedView, _SpanView
from fp.iteration._advance import _remaining_count
from fp.iteration._views import _Stride, _ZipView, _slice
from support.views import _MapView, _gather, _remaining_view, _repeat, _reverse


def text(var x: Int) -> String:
    return String(x)


def pair(var x: String, var y: Int) -> String:
    return x + "/" + String(y)


def composition() raises:
    comptime Labels = _MapView[_Stride, String, text]
    comptime Joined = _ZipView[Labels, _Stride, String, pair]
    for n in range(6):
        for m in range(6):
            for skip in range(min(n, m) + 1):
                var cursor = Joined(Labels(_Stride(1, n, 1)), _Stride(9, m, -1))._cursor()
                for i in range(skip):
                    assert_equal(next(cursor), pair(text(1 + i), 9 - i))
                var size = min(n, m) - skip
                var tail = _remaining_view(cursor^)
                assert_equal(len(tail), size)
                var result = _reverse(_slice(tail^, 0, size, 2))
                var expected = List[String]()
                for i in range(skip, min(n, m), 2):
                    expected.append(pair(text(1 + i), 9 - i))
                assert_equal(len(result), len(expected))
                for i in range(len(result)):
                    assert_equal(result[i], expected[len(expected) - 1 - i])
                    assert_equal(result.at(i).value(), result[i])
                assert_true(not result.at(-1) and not result.at(len(result)))

    var each = _repeat[True](_Stride(2, 3, 1), 2)
    assert_equal(collect_list(each^._cursor()), [2, 2, 3, 3, 4, 4])
    var cycle = _repeat[False](_Stride(2, 3, 1), 2)
    assert_equal(collect_list(cycle^._cursor()), [2, 3, 4, 2, 3, 4])
    assert_equal(len(_repeat[True](_Stride(0, 2, 1), 0)), 0)
    assert_equal(len(_repeat[False](_Stride(0, 0, 1), Int.max)), 0)


def own(var x: Int) -> OwnedPointer[Int]:
    return OwnedPointer(x)


def fresh_values() raises:
    comptime Boxes = _MapView[_Stride, OwnedPointer[Int], own]
    var twice = _repeat[True](Boxes(_Stride(7, 1, 1)), 2)
    var first = twice[0]
    first[] = 42
    var second = twice[1]
    assert_equal(first[], 42)
    assert_equal(second[], 7)


def bounds() raises:
    for start, stop, step in [(-1, 2, 1), (2, 1, 1), (0, 4, 1), (0, 3, 0), (0, 3, -1)]:
        var rejected = False
        try:
            _ = _slice(_Stride(0, 3, 1), start, stop, step)
        except:
            rejected = True
        assert_true(rejected)
    for times in [-1, Int.max // 2 + 1]:
        var rejected = False
        try:
            _ = _repeat[False](_Stride(0, 2, 1), times)
        except:
            rejected = True
        assert_true(rejected)
    var huge = _slice(_Stride(0, Int.max, 1), 1, Int.max, Int.max - 2)
    assert_equal(len(huge), 2)
    assert_equal(huge[1], Int.max - 1)
    assert_equal(len(_slice(_Stride(0, 4, 1), 4, 4)), 0)


@fieldwise_init
struct Probe(_IndexedView):
    # Test instrumentation only. The returned value is independent of the log.
    comptime Element = Int
    var log: ArcPointer[List[Int]]

    def __len__(self) -> Int:
        return 5

    def _read(self, index: Int) -> Int:
        self.log[].append(index)
        return index

    def __deinit__(deinit self):
        self.log[].append(-1)


def duplicate_reads(ids: List[Int]) raises:
    var log = ArcPointer(List[Int]())
    var source = _repeat[False](_reverse(_slice(Probe(log.copy()), 1, 5, 2)), 2)
    var gathered = _gather(source^, Span(ids))
    assert_equal(len(log[]), 0)
    assert_true(not gathered.at(-1) and not gathered.at(len(ids)))
    assert_equal(len(log[]), 0)
    var cursor = gathered^._cursor()
    assert_equal(next(cursor), 3)
    assert_equal(next(cursor), 3)
    assert_equal(next(cursor), 1)
    assert_equal(_remaining_count(cursor), Optional(1))
    assert_equal(log[], [3, 3, 1])
    _ = cursor^
    assert_equal(log[], [3, 3, 1, -1])

    # One immutable owner may back both the data and the indices.
    var alias = _gather(_SpanView(Span(ids)), Span(ids))
    assert_equal(collect_list(alias^._cursor()), [0, 0, 2, 3])


def invalid(ids: List[Int]) raises:
    var log = ArcPointer(List[Int]())
    var failed = False
    try:
        _ = _gather(Probe(log.copy()), Span(ids))
    except:
        failed = True
    assert_true(failed)
    assert_equal(log[], [-1])


def changed_positions() raises:
    var log = ArcPointer(List[Int]())
    var ids: List[Int] = [1]
    var view = _reverse(_gather(Probe(log.copy()), Span(ids)))
    ids[0] = 5
    assert_true(not view.at(0))
    ids[0] = -1
    assert_true(not view.at(0))
    assert_equal(len(log[]), 0)
    _ = view^
    assert_equal(log[], [-1])


def main() raises:
    changed_positions()
    composition()
    fresh_values()
    bounds()
    duplicate_reads([0, 0, 3, 2])
    invalid([1, 2, -1])
    invalid([1, 2, 5])
    var empty = List[Int]()
    assert_equal(len(_gather(_Stride(0, 0, 1), Span(empty))), 0)
