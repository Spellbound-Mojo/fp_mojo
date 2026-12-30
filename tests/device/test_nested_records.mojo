"""Project and reduce nested columns directly from dissimilar native storage."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.memory import ImmPointer
from std.testing import assert_equal, assert_true
from std.math import max
from fp.algebra import Monoid, SIMDSumMonoid
from fp.arrays import ParallelMonoid
from _fp_gpu._batch import _ProductBinding
from _fp_gpu._binding import _MappedBinding, _TensorBinding
from _fp_gpu._indexed_reduction import _ReductionSchedule, _enqueue_reduction
from _fp_gpu._materialize import _enqueue_into
from test_record_fields import _Columns, _RecordBinding
from _fp_gpu._reduction import _Encoded
from support.codecs import _ProductCodec
from _fp_gpu._value_codec import _ScalarWords


struct Peak[dtype: DType](Monoid):
    comptime Value = Scalar[Self.dtype]
    comptime Error = Never

    @staticmethod
    def empty() -> Self.Value:
        return Self.Value.min

    @staticmethod
    def combine(var x: Self.Value, var y: Self.Value) -> Self.Value:
        return max(x, y)


struct Policy[dtype: DType, peak: Bool](ParallelMonoid):
    # Each unsigned column has at most 33 items in [0, 6]. Even the
    # narrowest sum and every partial sum fit the original value type.
    comptime Algebra = Peak[Self.dtype] if Self.peak else SIMDSumMonoid[Self.dtype, 1]


comptime Leaf[dtype: DType, peak: Bool] = _Encoded[
    Policy[dtype, peak], _ScalarWords[dtype, .uint32]
]
comptime Summary[peak: Bool] = _ProductCodec[
    _ProductCodec[Leaf[.uint8, peak], Leaf[.uint16, peak]], Leaf[.uint32, peak]
]
comptime Row = Summary[False].Encoding.Value


def capture(x: UInt32) -> UInt32:
    return x


def project(weight: UInt32, var row: Row) -> UInt32:
    return weight * UInt32(row[0][0]) + UInt32(row[0][1]) + row[1]


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("nested record checks require a GPU")
    comptime n = 33
    var x = ctx.enqueue_create_buffer[.uint8](n)
    var y = ctx.enqueue_create_buffer[.uint16](n)
    var z = ctx.enqueue_create_buffer[.uint32](n)
    var host = ctx.enqueue_create_host_buffer[.uint32](n)
    var items = TileTensor(host, row_major[n]())
    for i in range(n):
        items[i] = UInt32(i % 7)
    x.enqueue_fill(UInt8(2))
    y.enqueue_fill(UInt16(3))
    ctx.enqueue_copy(z, host)
    var first = TileTensor(x, row_major[n]()).as_imm()
    var second = TileTensor(y, row_major[n]()).as_imm()
    var third = TileTensor(z, row_major[n]()).as_imm()
    comptime L = type_of(row_major[n]())
    comptime Pair = _Columns[
        _TensorBinding[.uint8, L, type_of(first).origin],
        _TensorBinding[.uint16, L, type_of(second).origin],
    ]
    comptime Records = _ProductBinding[
        _RecordBinding[Pair], _TensorBinding[.uint32, L, type_of(third).origin]
    ]
    var args = Records.Args(Pair.fields((first, second), n), third.copy())
    comptime assert Summary[False].Encoding == Summary[True].Encoding
    comptime assert Records.View.Element == Row
    var weight = UInt32(9)
    comptime Map = _MappedBinding[
        Records, UInt32, UInt32, UInt32, capture, project, origin_of(args), origin_of(weight),
    ]
    var mapped = Map.operands(ImmPointer(to=args), ImmPointer(to=weight))
    var output = ctx.enqueue_create_buffer[.uint32](n + 1)
    output.enqueue_fill(UInt32.max)
    _enqueue_into[Map](ctx, mapped, TileTensor(output, row_major[n + 1]()), n)
    var scratch = ctx.enqueue_create_buffer[.uint32](_ReductionSchedule(n).rows * Summary[False].Size)
    var answer = ctx.enqueue_create_buffer[.uint32](4)
    comptime for flag in range(2):
        comptime C = Summary[Bool(flag)]
        answer.enqueue_fill(UInt32.max)
        _enqueue_reduction[C, Records](ctx, args, scratch, answer, n)
        ctx.synchronize()
        with answer.map_to_host() as data:
            var words = TileTensor(data, row_major[4]())
            var row = C.Encoding.decode([words[0], words[1], words[2]])
            assert_equal(row[0][0], UInt8(2 if flag else 66))
            assert_equal(row[0][1], UInt16(3 if flag else 99))
            assert_equal(row[1], UInt32(6 if flag else 94))
            assert_equal(words[3], UInt32.max)
    with output.map_to_host() as data:
        var projected = TileTensor(data, row_major[n + 1]())
        for i in range(n):
            assert_equal(projected[i], UInt32(21 + i % 7))
        assert_equal(projected[n], UInt32.max)
    var short = args.copy()
    short.first.second.second.stop -= 1
    var failed = False
    try:
        Records.validate(short, n)
    except:
        failed = True
    assert_true(failed)
