# error: origin_of(inner)
from fp.iteration._sources import _SpanView
from support.selection import _packed
from support.lanes import _Less
from support.lanes import _matching
from fp.iteration._selection_views import _select


def check(items: List[Int32]):
    var outer = _packed[4](_select(_SpanView(Span(items)), _matching(_Less(Int32(3)))))
    var positions = _select(_SpanView(Span(items)), _matching(_Less(Int32(2))))
    var inner = _packed[4](positions^)
    var weights = outer.weights()
    weights = inner.weights()
    _ = weights[0]


def main():
    check([1, 2])
