# error: destination must match the reduction
from fp.numax import indexed
from numax.core import FloatLike
from numax.core.tensor import Static


def square[T: FloatLike](x: T) -> T:
    return x * x


def main() raises:
    var x = Static[.float32, 3]()
    var out = Static[.int32, 1]()
    indexed().map[square]().sum().run_into(out, x)
