# error: fold: paired consumers must borrow the same input
from fp.iteration import fold, count
from support.consumers import Observed


def main() raises:
    var x = 1
    _ = fold(range(2), count(), Observed[Int, Never, origin_of(x)](Pointer(to=x)), Observed[String, Never, origin_of(x)](Pointer(to=x)))
