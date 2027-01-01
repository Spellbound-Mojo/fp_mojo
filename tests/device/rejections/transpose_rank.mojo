# error: transpose requires a matrix
from fp.numax import indexed
from numax.core.tensor import Static


def main() raises:
    var cube = Static[.int32, 2, 2, 2]()
    _ = indexed().transpose().run(cube)
