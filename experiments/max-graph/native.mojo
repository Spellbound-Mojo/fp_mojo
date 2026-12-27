"""Run the Graph example through a direct MAX launch on the caller's stream."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from cases import expected, sample
from launch import enqueue


def check[dtype: DType](ctx: DeviceContext) raises:
    comptime T = Scalar[dtype]
    comptime capacity = 130
    var host = ctx.enqueue_create_host_buffer[dtype](capacity)
    var input = ctx.enqueue_create_buffer[dtype](capacity)
    var output = ctx.enqueue_create_buffer[dtype](capacity)
    var values = TileTensor(host, row_major(capacity))
    for i in range(capacity):
        values[i] = T(sample(i))
    ctx.enqueue_copy(input, host)
    for n in [1, 5, 31, 32, 33, 127, 128, 129]:
        var src = TileTensor(input, row_major(n)).as_imm()
        var dst = TileTensor(output, row_major(n))
        for numerator in [12, 24]:
            output.enqueue_fill(T(-1))
            enqueue(ctx, src, dst, T(numerator))
            ctx.synchronize()
            with output.map_to_host() as mapped:
                var result = TileTensor(mapped, row_major(capacity))
                for i in range(n):
                    assert_equal(result[i], T(expected(numerator, i)))
                assert_equal(result[n], T(-1))
    var failed = False
    output.enqueue_fill(T(-1))
    try:
        enqueue(ctx, TileTensor(input, row_major(Int(5))).as_imm(),
                TileTensor(output, row_major(Int(4))), T(12))
    except:
        failed = True
    assert_true(failed)
    ctx.synchronize()
    with output.map_to_host() as mapped:
        var result = TileTensor(mapped, row_major(capacity))
        for i in range(capacity):
            assert_equal(result[i], T(-1))


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("native projection requires an accelerator")
    check[.int16](ctx)
    check[.int32](ctx)
