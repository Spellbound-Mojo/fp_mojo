# error: origin_of(inner)
from fp.iteration._sources import _SpanView
from fp.iteration._masked import _packed
from fp.iteration._lanes import _Less
from fp.iteration._selection import _matching
from fp.iteration._selection_views import _select


def check(items: List[Int32]):
    var outer = _packed[4](_select(_SpanView(Span(items)), _matching(_Less(Int32(3)))))
    var positions = _select(_SpanView(Span(items)), _matching(_Less(Int32(2))))
    var inner = _packed[4](positions^)._into_positions()
    comptime Strategy = type_of(outer).S
    var weights = Strategy.weights[False](outer.positions)
    weights = Strategy.weights[False](inner)
    _ = weights[0]


def main():
    check([1, 2])
