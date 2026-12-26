# error: origin_of(local["element"])
from fp.iteration._sources import _SpanView
from fp.iteration._profile import _IntegerProfile
from fp.iteration._views import _gather_view


def check(anchor: List[Int]) raises:
    var local: List[Int] = [0, 1]
    var outside = _gather_view(_SpanView(Span(anchor)), _IntegerProfile[.int]([1, 0]))
    var inside = _gather_view(_SpanView(Span(local)), _IntegerProfile[.int]([1, 0]))
    outside = inside^
    _ = outside^


def main() raises:
    check([1, 0])
