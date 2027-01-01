# error: expected dense floating values
from fp.numax import indexed
from numax.core.tensor import Static


def main() raises:
    var x = Static[.int32, 3]()
    _ = indexed().mean().run(x)
