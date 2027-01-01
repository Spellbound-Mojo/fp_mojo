# error: tensor stages must be DevicePassable
from fp.numax import indexed
from numax.core.tensor import Static
from max.gpu.host import DeviceContext


def lookup(var x: Int32, var offsets: List[Int32]) -> Int32:
    return x + offsets[0]


def main() raises:
    var x = Static[.int32, 3](DeviceContext())
    var offsets: List[Int32] = [1]
    _ = indexed().map[lookup](offsets).run(x)
