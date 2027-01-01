# error: chained inputs must agree on the element type
from fp.numax import indexed
from numax.core.tensor import Static


def main() raises:
    var left = Static[.int32, 2]()
    var right = Static[.int64, 2]()
    _ = indexed().chain(indexed[1]()).run(left, right)
