# error: seed dtype must match the carry
from fp.numax import indexed
from numax.core.tensor import Static
from ordered import advance


def main() raises:
    var x = Static[.int16, 2]()
    var seeds = Static[.int64, 1]()
    _ = indexed().scan[advance](1).run(seeds, x)
