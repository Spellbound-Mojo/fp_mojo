# error: @10 no matching function in initialization
# error: violated constraint
# error: P.Input == F.Input
from fp.iteration._lanes import _Keep
from support.lanes import _Less
from fp.iteration._selection import _Rule


def main():
    _ = _Rule(_Less(Int32(4)), _Keep[.uint32]())
