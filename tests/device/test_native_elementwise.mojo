"""Compose ordinary public functions inside MAX's own strided traversal."""

from fp.functions import flow
from fp.arrays import stage
from layout import TileTensor, row_major
from max.algorithm import elementwise
from max.gpu.host import DeviceContext
from nn.slice import slice_dim_as_view
from std.sys.info import is_gpu
from std.testing import assert_equal
from std.utils.coord import Coord


def shift[dtype: DType](var x: Scalar[dtype]) -> Scalar[dtype]:
    return x + 3


def square[dtype: DType](var x: Scalar[dtype]) -> Scalar[dtype]:
    return x * x


def check[dtype: DType, use_static: Bool](ctx: DeviceContext) raises:
    comptime T = Scalar[dtype]
    comptime size = 99
    var host = ctx.enqueue_create_host_buffer[dtype](size)
    var data = TileTensor(host, row_major(size))
    for i in range(size):
        data[i] = T(i - 48)
    var input = ctx.enqueue_create_buffer[dtype](size)
    ctx.enqueue_copy(input, host)
    var output = ctx.enqueue_create_buffer[dtype](size)
    output.enqueue_fill(T(-1))
    var src = slice_dim_as_view[dtype, 0](TileTensor(input, row_major(size)).as_imm(), 1, size, 3)
    var dst = slice_dim_as_view[dtype, 0](TileTensor(output, row_major(size)), 0, size, 3)

    def apply[width: Int, alignment: Int = 1](index: Coord) {var}:
        comptime assert is_gpu()
        var i = Int(index[0])
        comptime if use_static:
            dst[i] = flow(stage[shift[dtype]](), stage[square[dtype]]())(src[i])
        else:
            dst[i] = flow(shift[dtype], square[dtype])(src[i])

    elementwise[1](apply, Coord(Int(src.dim[0]())), ctx)
    ctx.synchronize()
    with output.map_to_host() as mapped:
        var values = TileTensor(mapped, row_major(size))
        for i in range(size):
            var x = i + 1 - 48 + 3
            assert_equal(values[i], T(x * x if i % 3 == 0 else -1))


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("MAX elementwise requires a GPU")
    # Keep both callback representations under test on every backend.
    check[.int16, False](ctx)
    check[.int16, True](ctx)
    check[.float32, False](ctx)
    check[.float32, True](ctx)
