# error: @8 no matching function in initialization
# error: violated constraint
# error: A.Output == B.Input
from fp.iteration._selection import _Less, _Minimum, _Then


def main():
    _ = _Then(_Less(Int32(4)), _Minimum(Int32(7)))
