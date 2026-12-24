# error: origin_of(local["element"])
from fp.iteration._masked import _masked


def check(anchor: List[Int32]) raises:
    var local: List[Int32] = [3, 1]
    var expected = _masked[4](Span(anchor), 2)
    var actual = _masked[4](Span(local), 2)
    expected = actual^
    _ = expected^


def main() raises:
    check([1, 3])
