"""Run the Graph example through a direct MAX launch on the caller's stream."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.memory import ImmPointer
from std.testing import assert_equal, assert_true
from _fp_gpu._binding import _BoundUnary, _TensorBinding, _ValueCapture
from _fp_gpu._materialize import _enqueue_into
from guarded import Chain, chain
from cases import expected, sample
from launch import enqueue


def check[dtype: DType](ctx: DeviceContext) raises:
    comptime T = Scalar[dtype]
    comptime capacity = 130
    var host = ctx.enqueue_create_host_buffer[dtype](capacity)
    var input = ctx.enqueue_create_buffer[dtype](capacity)
    var output = ctx.enqueue_create_buffer[dtype](capacity)
    var wide = ctx.enqueue_create_buffer[.int64](capacity)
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
            var operands = SIMD[dtype, 2](T(numerator), T(1 - numerator))
            comptime Source = _TensorBinding[dtype, type_of(row_major(n)), type_of(src).origin]
            comptime Mapped = _BoundUnary[
                Source, type_of(operands), Chain[dtype, .int64], chain[dtype, .int64],
                origin_of(src), origin_of(operands),
            ]
            comptime assert _ValueCapture[Mapped]
            var args = Mapped.operands(ImmPointer(to=src), ImmPointer(to=operands))
            wide.enqueue_fill(Int64(-99))
            _enqueue_into[Mapped](ctx, args, TileTensor(wide, row_major(capacity)), n)
            ctx.synchronize()
            with wide.map_to_host() as mapped:
                var result = TileTensor(mapped, row_major(capacity))
                for i in range(n):
                    assert_equal(result[i], Int64(expected(numerator, i) + 1 - numerator))
                assert_equal(result[n], Int64(-99))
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
