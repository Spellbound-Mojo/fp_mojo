# error: origin_of(local["element"])
from fp.iteration._sources import _SpanView
from fp.iteration._masked import _packed
from fp.iteration._lanes import _Less
from fp.iteration._selection import _matching
from fp.iteration._selection_views import _select


def check(anchor: List[Int32]) raises:
    var local: List[Int32] = [3, 1]
    var rule = _matching(_Less(Int32(2)))
    var expected = _packed[4](_select(_SpanView(Span(anchor)), rule.copy()))
    var actual = _packed[4](_select(_SpanView(Span(local)), rule^))
    expected = actual^
    _ = expected^


def main() raises:
    check([1, 3])
