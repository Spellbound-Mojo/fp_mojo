# error: origin_of(inner)
from fp.iteration._masked import _masked


def check(items: List[Int32]):
    var outer = _masked[4](Span(items), 3)
    var inner = _masked[4](Span(items), 2)
    var weights = outer._weights[False]()
    weights = inner._weights[False]()
    _ = weights[0]


def main():
    check([1, 2])
