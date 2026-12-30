"""Selection retains input positions until the ordered compact adapter runs."""

from std.builtin.rebind import rebind_var
from std.iter import next
from std.itertools import take
from std.testing import assert_equal, assert_true
from fp.iteration import collect_list, compact, zip_with
from fp.iteration._advance import _remaining_count
from support.selection import _scalar
from fp.iteration._lanes import AtLeast
from support.lanes import _Minimum
from fp.iteration._selection import _Rule
from fp.iteration._selection_views import _select
from fp.iteration._sources import _ContiguousCursor, _IndexedView, _SpanCursor, _SpanView
from fp.iteration._views import _Stride, _ZipView, _slice
from support.views import _MapView, _gather, _gather_view, _remaining_view, _reverse


comptime Rule = _Rule[AtLeast[.int32], _Minimum[.int32]]


def narrow(var x: Int) -> Int32:
    return Int32(x)


def add(var x: Int, var y: Int) -> Int:
    return x + y


def pair(var x: Int32, var y: Int32) -> Int32:
    return 10 * x + y


def verify[V: _IndexedView](
    var view: V, rule: Rule, inputs: List[Int32]
) raises where V.Element == Int32:
    var positions = _select(view^, rule.copy())
    assert_equal(len(positions), len(inputs))
    assert_true(not positions.at(-1) and not positions.at(len(inputs)))
    var dense = List[Int32]()
    var expected_prefix = List[Int64]()
    var total = Int64(0)
    for i in range(len(inputs)):
        var x = inputs[i]
        var expected = Optional[Int32]()
        if x >= 0:
            var value = min(x, Int32(7))
            expected = Optional(value)
            dense.append(value)
            total += Int64(value)
        expected_prefix.append(total)
        # A rejection is a valid read whose payload is absent.
        var checked = positions.at(i)
        assert_true(Bool(checked))
        assert_equal(rebind_var[Optional[Int32]](checked.unsafe_take()), expected)
        assert_equal(rebind_var[Optional[Int32]](positions[i]), expected)
    var query = _scalar(positions^)
    assert_equal(query.any(), len(dense) != 0)
    assert_equal(query.all(), len(dense) == len(inputs))
    assert_equal(query.count(), len(dense))
    assert_equal(query.find(), Optional(dense[0]) if dense else Optional[Int32]())
    assert_equal(query.total(), total)
    var prefix = List[Int64](length=len(inputs) + 1, fill=91)
    assert_equal(query.scan(prefix), total)
    expected_prefix.append(91)
    assert_equal(prefix, expected_prefix)
    var packed = List[Int32](length=len(inputs) + 1, fill=92)
    assert_equal(query.compact(packed), len(dense))
    for i in range(len(packed)):
        assert_equal(packed[i], dense[i] if i < len(dense) else Int32(92))

    var cursor = query^._into_positions()._cursor()
    comptime assert not conforms_to(type_of(cursor), _ContiguousCursor)
    assert_equal(_remaining_count(cursor), Optional(len(inputs)))
    var matches = compact(cursor^)
    if len(inputs):
        assert_true(not _remaining_count(matches))
    assert_equal(rebind_var[List[Int32]](collect_list(matches^)), dense)


def families(rule: Rule) raises:
    var items: List[Int32] = [91, 92, -2, 0, 3, 12, -1, 93]
    var cursor = _SpanCursor(items)
    assert_equal(next(cursor), Int32(91))
    var window = _remaining_view(cursor^._drop(1)._take(5))
    assert_equal(window.items.unsafe_ptr(), Span(items)[2:7].unsafe_ptr())
    verify(window.copy(), rule, [-2, 0, 3, 12, -1])

    comptime Generated = _MapView[_Stride, Int32, narrow]
    for n in range(18):
        var expected = List[Int32]()
        for i in range(n):
            expected.append(Int32(i - 3))
        verify(Generated(_Stride(-3, n, 1)), rule, expected)

    var indices: List[Int] = [3, 0, 1, 3, 2, 0]
    var gathered = _reverse(_gather(window^, Span(indices)))
    verify(gathered^, rule, [-2, 3, 12, 0, -2, 12])

    comptime Pairs = _ZipView[_Stride, _Stride, Int, add]
    comptime Mapped = _MapView[Pairs, Int32, narrow]
    for a in range(8):
        for b in range(8):
            var expected = List[Int32]()
            for i in range(min(a, b)):
                expected.append(Int32(3 * i - 3))
            var zipped = Pairs(_Stride(-5, a, 1), _Stride(2, b, 2))
            verify(Mapped(zipped^), rule, expected)


def alignment(rule: Rule) raises:
    var values: List[Int32] = [-2, 0, 3, 12, -1]
    var positions = _select(_SpanView(values), rule.copy())
    var first_inputs = _slice(positions.copy(), 0, 2)
    assert_equal(collect_list(compact(first_inputs^._cursor())), [0])
    var first_matches = take(compact(positions.copy()._cursor()), 2)
    assert_equal(collect_list(first_matches^), [0, 3])

    # Moving a partially consumed cursor keeps the next input position.
    var cursor = positions.copy()._cursor()
    assert_true(not next(cursor))
    var tail = _remaining_view(cursor^)
    assert_equal(len(tail), 4)
    assert_equal(tail[0], Optional(Int32(0)))
    assert_equal(collect_list(compact(tail^._cursor())), [0, 3, 7])

    # Zip by match number. Only one input position passes both predicates.
    var other: List[Int32] = [1, -3, 4, -1, 5]
    var right = _select(_SpanView(other), rule.copy())
    var pairs = zip_with(compact(positions^._cursor()), compact(right^._cursor()), pair)
    assert_equal(collect_list(pairs^), [1, 34, 75])


def checked_gathers(rule: Rule) raises:
    # Checked access must preserve failure through both zip operands and
    # through a gather used to generate positions for another gather.
    var left: List[Int] = [0, 1]
    var right: List[Int] = [1, 0]
    var indices = _gather(_Stride(0, 2, 1), Span(left))
    var a = _gather_view(_Stride(-1, 2, 1), indices^)
    var b = _reverse(_gather(_Stride(0, 2, 1), Span(right)))
    comptime Pairs = _ZipView[type_of(a), type_of(b), Int, add]
    var mapped = _MapView[Pairs, Int32, narrow](Pairs(a^, b^))
    var positions = _select(mapped^, rule.copy())
    var rejected = positions.at(0)
    assert_true(Bool(rejected) and not rejected.value())
    assert_equal(positions.at(1).value(), Optional(Int32(1)))
    left[0] = 2
    right[0] = -1
    assert_true(not positions.at(0) and not positions.at(1))


def main() raises:
    var rule = Rule(AtLeast(Int32(0)), _Minimum(Int32(7)))
    families(rule)
    alignment(rule)
    checked_gathers(rule)
