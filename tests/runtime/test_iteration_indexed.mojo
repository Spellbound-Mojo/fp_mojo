"""Private indexed views keep a finite suffix and move their owners safely."""

from std.collections import Array
from std.iter import next
from std.testing import assert_equal, assert_true
from algebra_support.alignment import i4_done
from fp._internal.native_collections import _TrivialArrayElement
from fp.iteration import collect_list, iterated
from fp.iteration._advance import _remaining_count
from fp.iteration._sources import _array_cursor
from fp.iteration._views import _range_pairs


def decimal(var a: Int, var b: Int) -> Int:
    return 10 * a + b


def label(var a: Int, var b: Int) -> String:
    return String(a) + "/" + String(b)


def ranges() raises:
    comptime Pairs = _range_pairs[Int, decimal]
    for n in range(5):
        for m in range(5):
            for skip in range(min(n, m) + 1):
                var pairs = Pairs(-2, n - 2, 7, 7 + m, consumed=skip)
                var size = min(n, m) - skip
                assert_equal(len(pairs), size)
                for i in range(size):
                    assert_equal(pairs[i], decimal(-2 + skip + i, 7 + skip + i))
                var cursor = pairs^._cursor()
                for i in range(size):
                    assert_equal(_remaining_count(cursor), Optional(size - i))
                    assert_equal(next(cursor), decimal(-2 + skip + i, 7 + skip + i))
                i4_done(cursor)
                assert_equal(_remaining_count(cursor), Optional(0))

    var texts = _range_pairs[String, label](1, 5, 2, 5)
    var cursor = texts^._cursor()
    assert_equal(next(cursor), "1/2")
    assert_equal(collect_list(cursor^), ["2/3", "3/4"])
    assert_equal(len(Pairs(4, -3, 0, 2)), 0)
    assert_equal(len(Pairs(0, Int.max, 0, Int.max, consumed=Int.max)), 0)
    for skip in [-1, 3]:
        var rejected = False
        try:
            _ = Pairs(0, 2, 1, 6, consumed=skip)
        except:
            rejected = True
        assert_true(rejected)
    var overflow = False
    try:
        _ = Pairs(Int.min, Int.max, Int.min, 0)
    except:
        overflow = True
    assert_true(overflow)


def arrays() raises:
    comptime assert _TrivialArrayElement[Int]
    comptime assert not _TrivialArrayElement[String]
    var empty = _array_cursor(Array[Int, 0]())
    i4_done(empty)
    var items: Array[Int, 4] = [7, 8, 9, 10]
    var cursor = _array_cursor(items^)
    assert_equal(next(cursor), 7)
    var moved = iterated(cursor^)
    assert_equal(_remaining_count(moved), Optional(3))
    assert_equal(moved^.to_list(), [8, 9, 10])


def borrowed(anchor: Int) raises:
    var pointer = Pointer(to=anchor)
    var borrowed: Array[type_of(pointer), 2] = [pointer, pointer]
    var pointers = _array_cursor(borrowed^)
    assert_equal(next(pointers)[], anchor)
    assert_equal(_remaining_count(pointers), Optional(1))


def main() raises:
    ranges()
    arrays()
    borrowed(19)
