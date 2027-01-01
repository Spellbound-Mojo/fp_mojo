# error: matrix sums must preserve input positions
from fp.numax import indexed
from numax.core.tensor import Static


def main() raises:
    var x = Static[.int32, 2, 3]()
    _ = indexed().slice(0, 6).sum(axis=1).run(x)
