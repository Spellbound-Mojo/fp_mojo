# error: group input must match the values
from fp.arrays import stage
from fp.numax import indexed
from numax.core.tensor import Static
from coordinate_jobs import total


def key(var x: Float32) -> Float32:
    return x


def main() raises:
    var x = Static[.float32, 2]()
    _ = indexed().group_by[total](stage[key]()).run(x)
