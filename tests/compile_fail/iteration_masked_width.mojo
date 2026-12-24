# error: masked width must be in 1 through 16
from fp.iteration._masked import _masked


def main() raises:
    var items: List[Int32] = [0]
    _ = _masked[32](Span(items), 1)
