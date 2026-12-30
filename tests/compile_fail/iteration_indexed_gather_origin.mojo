# error: origin_of(local["element"])
from fp.iteration._views import _Stride
from support.views import _gather


def check(anchor: List[Int]) raises:
    var local: List[Int] = [0, 1]
    var expected = _gather(_Stride(0, 2, 1), Span(anchor))
    var actual = _gather(_Stride(0, 2, 1), Span(local))
    expected = actual^
    _ = expected^


def main() raises:
    check([1, 0])
