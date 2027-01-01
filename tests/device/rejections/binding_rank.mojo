# error: expected a vector
from fp_numax import indexed
from numax.core.tensor import Static


def main() raises:
    var matrix = Static[.int32, 2, 3]()
    _ = indexed().sum().run(matrix)
