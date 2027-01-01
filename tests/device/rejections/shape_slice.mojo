# error: multidimensional jobs must preserve positions
from fp.numax import indexed
from numax.core.tensor import Static
from max.gpu.host import DeviceContext


def add(var x: Int32, var y: Int32) -> Int32:
    return x + y


def main() raises:
    var x = Static[.int32, 2, 3](DeviceContext())
    # A length-preserving slice still names a vector position inside a zip.
    _ = indexed().zip_with[add](indexed[1]().slice(0, 6)).run(x, x)
