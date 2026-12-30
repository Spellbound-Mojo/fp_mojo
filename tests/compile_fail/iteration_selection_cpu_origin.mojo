# error: origin_of(local["element"])
from fp.iteration._cpu_selection import _cpu
from fp.iteration._sources import _SpanView
from fp.iteration._lanes import _Less
from fp.iteration._selection import _matching
from fp.iteration._selection_views import _select


def check(anchor: List[Int32]):
    var local: List[Int32] = [3, 1]
    var rule = _matching(_Less(Int32(2)))
    var outside = _cpu(_select(_SpanView(Span(anchor)), rule.copy()))
    var inside = _cpu(_select(_SpanView(Span(local)), rule^))
    outside = inside^
    _ = outside^


def main():
    check([1, 3])
