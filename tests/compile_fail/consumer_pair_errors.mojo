# error: fold: incompatible consumer errors
from support.consumers import Observed


def main():
    var x = 1
    _ = Observed[Int, Error, origin_of(x)](Pointer(to=x)) & Observed[Int, StopIteration, origin_of(x)](Pointer(to=x))
