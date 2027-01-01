"""Use ordinary pure effects in a caller-owned MAX kernel."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal
from std.utils.coord import Coord
from max.algorithm import elementwise
from test_pure_host import Local, inputs, n, reference


comptime fields = 4
comptime size = fields * n


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("pure array checks require a GPU")
    var host = ctx.enqueue_create_host_buffer[.int32](n)
    var data = ctx.enqueue_create_buffer[.int32](n)
    var result = ctx.enqueue_create_buffer[.int32](size + 1)
    var values = TileTensor(host, row_major(n))
    var xs = inputs()
    for i in range(n):
        values[i] = xs[i]
    ctx.enqueue_copy(data, host)
    var input = TileTensor(data, row_major(n)).as_imm()
    for delta in [Int32(-4), 0, 3]:
        var cpu = reference(xs, delta)
        var dst = TileTensor(result, row_major(size + 1))

        def apply[w: Int, alignment: Int = 1](pos: Coord) {var input, var delta, var dst}:
            var i = Int(pos[0])
            var values = Local(delta).call(input[i])
            comptime for j in range(fields):
                dst[i * fields + j] = values[j // 2][j % 2]

        result.enqueue_fill(-91)
        elementwise[1](apply, Coord(n), ctx)
        ctx.synchronize()
        with result.map_to_host() as mapped:
            var actual = TileTensor(mapped, row_major(size + 1))
            for i in range(n):
                comptime for j in range(fields):
                    assert_equal(actual[fields * i + j], cpu[i][j//2][j%2])
            assert_equal(actual[size], Int32(-91))
