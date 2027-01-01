# error: multidimensional jobs must preserve positions
from fp.numax import indexed
from numax.core.tensor import Static


def main() raises:
    var x = Static[.int32, 2, 2]()
    _ = indexed().take(4).slice(0, 1, axis=1).run(x)
