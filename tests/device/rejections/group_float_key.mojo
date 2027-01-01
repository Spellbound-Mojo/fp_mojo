# error: grouping requires integral keys
from fp.arrays import stage
from fp.numax import indexed
from numax.core.tensor import Static
from coordinate_jobs import total


def key(var x: Int32) -> Float32:
    return Float32(x)


def main() raises:
    var x = Static[.int32, 2]()
    _ = indexed().group_by[total](stage[key]()).run(x)
