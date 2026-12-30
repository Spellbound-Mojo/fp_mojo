# error: origin_of(local["element"])
from fp.iteration._lanes import _Keep
from support.lanes import _Less
from fp.iteration._selection import _Rule
from fp.iteration._selection_views import _select
from fp.iteration._sources import _SpanView
from support.views import _gather, _reverse


def check(data: List[Int32], anchor: List[Int]) raises:
    var local: List[Int] = [0, 0]
    var rule = _Rule(_Less(Int32(3)), _Keep[.int32]())
    var outer = _select(_reverse(_gather(_SpanView(data), Span(anchor))), rule.copy())
    var inner = _select(_reverse(_gather(_SpanView(data), Span(local))), rule^)
    outer = inner^
    _ = outer[0]


def main() raises:
    check([1, 2], [1, 0])
