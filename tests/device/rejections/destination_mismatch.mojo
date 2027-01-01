# error: destination must match the projection
from fp.numax import indexed
from numax.core.tensor import Static


def main() raises:
    var x = Static[.int32, 4]()
    var output = Static[.int64, 4]()
    indexed().run_into(output, x)
