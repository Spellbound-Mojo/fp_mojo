# error: destination must match the reduction
from fp.numax import indexed
from numax.core.tensor import Static


def main() raises:
    # Same width does not license interpreting an integer total as a float.
    var x = Static[.int32, 3]()
    var out = Static[.float32, 1]()
    indexed().sum().run_into(out, x)
