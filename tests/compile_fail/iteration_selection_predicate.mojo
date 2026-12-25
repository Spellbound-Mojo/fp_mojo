# error: @8 no matching function in initialization
# error: violated constraint
# error: P.Output == DType.bool
from fp.iteration._selection import _Keep, _Minimum, _Rule


def main():
    _ = _Rule(_Minimum(Int32(4)), _Keep[.int32]())
