# error: origin_of(local["element"])
from fp.iteration._sources import _SpanCursor
from fp.iteration._contiguous import _contiguous_runs


def check(anchor: List[Int]):
    var local: List[Int] = [1, 1, 2]
    var outer = _contiguous_runs[4](_SpanCursor(Span(anchor)))
    var inner = _contiguous_runs[4](_SpanCursor(Span(local)))
    outer = inner^
    _ = outer^


def main():
    check([3, 4])
