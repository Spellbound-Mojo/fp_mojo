"""Indexed maps support shared stages without requiring copies or fixed lanes."""

from std.testing import assert_equal, assert_true
from std.os import abort
from fp.functions import as_unary, flow
from fp.iteration._cpu_selection import _cpu
from fp.iteration._selection import _guarded
from fp.iteration._selection_views import _select
from fp.iteration._sources import _SpanView
from fp.iteration._views import _map_independent, _Stride


def widen(var x: Int) -> Int64:
    return Int64(x)


def positive(var x: Int16) -> Bool:
    return x > 0


def reciprocal(var x: Int16) -> Int32:
    if x <= 0:
        abort("projection saw an inactive position")
    return 120 // Int32(x)


def guarded() raises:
    var values = List[Int16]()
    for i in range(257):
        values.append(Int16(i % 5 - 2))
    for n in [0, 1, 7, 31, 32, 33, 257]:
        var rule = _guarded(as_unary(positive), as_unary(reciprocal))
        var query = _cpu(_select(_SpanView(Span(values)[:n]), rule^))
        var output = List[Int32](length=n + 1, fill=-1)
        var expected = 2 * (n // 5) + max(0, n % 5 - 3)
        assert_equal(query.count(), expected)
        assert_equal(query.compact(output), expected)
        for i in range(expected):
            assert_equal(output[i], Int32(120 if i % 2 == 0 else 60))
        assert_equal(output[expected], Int32(-1))


def main() raises:
    guarded()
    for offset in [-3, 8]:
        def shift(var x: Int) {offset} -> Int:
            return x + offset

        var view = _map_independent(_Stride(-2, 4, 3), flow(as_unary(shift), widen))
        for i in [3, 1, 0, 1, 2]:
            assert_equal(view[i], Int64(-2 + i * 3 + offset))
        assert_true(not view.at(-1))
        assert_true(not view.at(4))
