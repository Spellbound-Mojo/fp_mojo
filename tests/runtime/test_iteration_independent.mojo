"""Indexed maps support shared stages without requiring copies or fixed lanes."""

from std.testing import assert_equal, assert_true
from fp.functions import as_unary, flow
from fp.iteration._views import _map_independent, _Stride


def widen(var x: Int) -> Int64:
    return Int64(x)


def main() raises:
    for offset in [-3, 8]:
        def shift(var x: Int) {offset} -> Int:
            return x + offset

        var view = _map_independent(_Stride(-2, 4, 3), flow(as_unary(shift), widen))
        for i in [3, 1, 0, 1, 2]:
            assert_equal(view[i], Int64(-2 + i * 3 + offset))
        assert_true(not view.at(-1))
        assert_true(not view.at(4))
