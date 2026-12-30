# error: @10 no matching function in initialization
# error: violated constraint
# error: P.Output == DType.bool
from fp.iteration._lanes import _Keep
from support.lanes import _Minimum
from fp.iteration._selection import _Rule


def main():
    _ = _Rule(_Minimum(Int32(4)), _Keep[.int32]())
