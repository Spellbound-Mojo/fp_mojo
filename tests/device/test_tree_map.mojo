"""A tree of shared stages can change leaf types independently of storage."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.callables import Unary
from fp.functions import Split, split
from fp_gpu import ProductWords, ScalarWords, resident


@fieldwise_init
struct Adjust[dtype: DType, result: DType, scale: Bool](Unary, Copyable):
    comptime Arg = Scalar[Self.dtype]
    comptime Out = Scalar[Self.result]
    var operand: Int32

    def call(self, var x: Self.Arg) -> Self.Out:
        comptime if Self.scale:
            return x.cast[Self.result]() * self.operand.cast[Self.result]()
        else:
            return x.cast[Self.result]() + self.operand.cast[Self.result]()


comptime A[scale: Bool] = Adjust[.int8, .int16, scale]
comptime B[scale: Bool] = Adjust[.int16, .int32, scale]
comptime C[scale: Bool] = Adjust[.int32, .int32, scale]
comptime Tree[scale: Bool] = Split[Split[A[scale], B[scale]], C[scale]]
comptime W = ScalarWords[.int32]
comptime Rows = ProductWords[ProductWords[ScalarWords[.int16, .int32], W], W]


def build[scale: Bool](arg: Int32) -> Tree[scale]:
    return split(split(A[scale](arg), B[scale](arg+1)), C[scale](arg+2))


def check[scale: Bool](ctx: DeviceContext) raises:
    var a = ctx.enqueue_create_buffer[.int8](33)
    var b = ctx.enqueue_create_buffer[.int16](33)
    var c = ctx.enqueue_create_buffer[.int32](33)
    a.enqueue_fill(4)
    b.enqueue_fill(7)
    c.enqueue_fill(-3)
    var result = ctx.enqueue_create_buffer[.int32](100)
    result.enqueue_fill(-999)
    var x = resident(TileTensor(a, row_major(33)).as_imm())
    var y = resident(TileTensor(b, row_major(33)).as_imm())
    var z = resident(TileTensor(c, row_major(33)).as_imm())
    var rows = x^.pair(y^).pair(z^).map[Int32, Tree[scale], build[scale]](Int32(2))
    var failed = False
    try:
        rows.enqueue_rows[Rows](ctx, TileTensor(result, row_major(98)))
    except:
        failed = True
    assert_true(failed)
    rows.enqueue_rows[Rows](ctx, TileTensor(result, row_major(100)))
    ctx.synchronize()
    with result.map_to_host() as host:
        var data = TileTensor(host, row_major(100))
        for i in range(33):
            assert_equal(data[3*i], Int32(8 if scale else 6))
            assert_equal(data[3*i+1], Int32(21 if scale else 10))
            assert_equal(data[3*i+2], Int32(-12 if scale else 1))
        assert_equal(data[99], Int32(-999))


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("tree map requires an accelerator")
    check[False](ctx)
    check[True](ctx)
