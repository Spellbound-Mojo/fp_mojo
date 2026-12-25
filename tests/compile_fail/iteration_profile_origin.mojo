# error: origin_of(local["element"])
from fp.iteration._views import _ProfiledInts, _SpanView, _gather_view


def check(anchor: List[Int]) raises:
    var local: List[Int] = [0, 1]
    var outside = _gather_view(_SpanView(Span(anchor)), _ProfiledInts([1, 0]))
    var inside = _gather_view(_SpanView(Span(local)), _ProfiledInts([1, 0]))
    outside = inside^
    _ = outside^


def main() raises:
    check([1, 0])
