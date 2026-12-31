# error: fold: paired consumers must borrow the same input
from support.consumers import Observed


def main():
    var x = 1
    _ = Observed[Int, Never, origin_of(x)](Pointer(to=x)) & Observed[String, Never, origin_of(x)](Pointer(to=x))
