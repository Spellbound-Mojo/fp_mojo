# error: fold: incompatible consumer errors
from fp.iteration import fold, count
from support.consumers import Observed


def main() raises:
    var x = 1
    _ = fold(range(2), count(), Observed[Int, Error, origin_of(x)](Pointer(to=x)), Observed[Int, StopIteration, origin_of(x)](Pointer(to=x)))
