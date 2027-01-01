# error: tensor stages must be DevicePassable
from fp.arrays import Above
from fp.numax import indexed
from max.gpu.host import DeviceContext
from numax.core.tensor import Static
from selection import HostOnly


def main() raises:
    var x = Static[.int32, 3](DeviceContext())
    var offsets: List[Int32] = [1]
    _ = indexed().filter(Above(Int32(0))).map(HostOnly(offsets^)).run(x)
