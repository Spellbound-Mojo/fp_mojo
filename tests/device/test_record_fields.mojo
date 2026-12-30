"""Read the same typed rows through two columns or an interleaved tensor."""

from layout import TensorLayout, TileTensor, row_major
from layout.tensor_engine import DefaultEngine, TensorEngine
from max.gpu.host import DeviceContext
from std.memory import ImmPointer
from std.sys.info import align_of, size_of
from std.testing import assert_equal, assert_true
from fp.callables import Unary
from _fp_gpu._batch import _Axis, _OnAxis, _ProductBinding
from _fp_gpu._binding import _DeviceBinding, _TensorBinding, _BoundUnary
from _fp_gpu._materialize import _enqueue_into
from _fp_gpu._prefix import _PrefixSchedule, _enqueue_prefix
from _fp_gpu._reduction import _SumCodec


comptime _Fields[L: _DeviceBinding, R: _DeviceBinding] = _ProductBinding[
    _OnAxis[L], _OnAxis[R]
]


trait _RecordLayout:
    """Map physical storage onto two logical fields in declaration order."""

    comptime Left: _DeviceBinding
    comptime Right: _DeviceBinding
    comptime Storage: Copyable & Deinitable

    @staticmethod
    def fields(
        var storage: Self.Storage, n: Int, start: Int = 0,
    ) raises -> _Fields[Self.Left, Self.Right].Args:
        ...


comptime _RecordBinding[F: _RecordLayout] = _Fields[F.Left, F.Right]


def _record_args[L: _DeviceBinding, R: _DeviceBinding, step: Int](
    var left: L.Args, var right: R.Args, n: Int, start: Int,
) raises -> _Fields[L, R].Args:
    """Offsets are in storage elements. Extent checks stay with each axis."""
    comptime assert step == 1 or step == 2
    if start < 0 or start % step != 0 or not 0 <= n <= (Int(Int32.max) - start) // step:
        raise Error("invalid record offset or count")
    var stop = Int32(start + n * step)
    var second = Int32(start + Int(step == 2 and n > 0))
    return _Fields[L, R].Args(
        _OnAxis[L].Args(left^, _Axis(Int32(start), stop, Int32(step))),
        _OnAxis[R].Args(right^, _Axis(second, stop, Int32(step))),
    )


struct _Columns[L: _DeviceBinding, R: _DeviceBinding](_RecordLayout):
    """Each column retains its own element type, origin and extent."""
    comptime Left = Self.L
    comptime Right = Self.R
    comptime Storage = Tuple[Self.Left.Args, Self.Right.Args]

    @staticmethod
    def fields(
        var storage: Self.Storage, n: Int, start: Int = 0,
    ) raises -> _Fields[Self.Left, Self.Right].Args:
        var (left, right) = storage^
        return _record_args[Self.Left, Self.Right, 1](left^, right^, n, start)


struct _PackedFields[
    first: DType, second: DType, L: TensorLayout, origin: ImmOrigin,
    E: TensorEngine = DefaultEngine[element_width=1],
](_RecordLayout):
    """Both fields borrow the same native tensor of unpadded records."""
    comptime Left = _TensorBinding[Self.first, Self.L, Self.origin, Self.E]
    comptime Right = _TensorBinding[Self.second, Self.L, Self.origin, Self.E]
    comptime Storage = Self.Left.Args

    @staticmethod
    def fields(
        var storage: Self.Storage, n: Int, start: Int = 0,
    ) raises -> _Fields[Self.Left, Self.Right].Args:
        comptime assert size_of[Scalar[Self.first]]() == size_of[Scalar[Self.second]](), (
            "packed fields require equal element widths"
        )
        comptime assert align_of[Scalar[Self.first]]() >= align_of[Scalar[Self.second]](), (
            "packed fields require compatible alignment"
        )
        return _record_args[Self.Left, Self.Right, 2](
            storage, storage.bitcast[Self.second](), n, start,
        )


comptime Row = Tuple[Int32, UInt32]


@fieldwise_init
struct Weighted(Unary):
    comptime Arg = Row
    comptime Out = Int64
    var weight: Int64

    def call(self, var arg: Row) -> Int64:
        return self.weight * Int64(arg[0]) + Int64(arg[1])


def capture(x: Int64) -> Weighted:
    return Weighted(x)


comptime batches = 3
comptime width = 33
comptime count = batches * width
comptime Layout = type_of(row_major(1))


def check[F: _RecordLayout, packed: Bool](ctx: DeviceContext, storage: F.Storage) raises:
    comptime Records = _RecordBinding[F]
    var rows = F.fields(storage.copy(), count)
    var weight = Int64(7)
    comptime B = _BoundUnary[
        Records, Int64, Weighted, capture, origin_of(rows), origin_of(weight),
    ]
    var args = B.operands(ImmPointer(to=rows), ImmPointer(to=weight))
    var out_values = ctx.enqueue_create_buffer[.int64](count)
    var prefixes = ctx.enqueue_create_buffer[.int64](count)
    var totals = ctx.enqueue_create_buffer[.int64](batches)
    var scratch = ctx.enqueue_create_buffer[.int64](_PrefixSchedule(width).rows * batches)
    var output = ctx.enqueue_create_host_buffer[.int64](count)
    var scan = ctx.enqueue_create_host_buffer[.int64](count)
    var sums = ctx.enqueue_create_host_buffer[.int64](batches)
    _enqueue_into[B](ctx, args, TileTensor(out_values, row_major(count)), count)
    _enqueue_prefix[_SumCodec, B, False, False](ctx, args, scratch, totals, prefixes, width, batches)
    ctx.enqueue_copy(output, out_values)
    ctx.enqueue_copy(scan, prefixes)
    ctx.enqueue_copy(sums, totals)
    ctx.synchronize()
    assert_equal(8 * len(scratch), 840)
    assert_equal(8 * (len(output) + len(scan) + len(sums)), 1608)
    var values = TileTensor(output, row_major(count))
    var answers = TileTensor(sums, row_major(batches))
    var partials = TileTensor(scan, row_major(count))
    for batch in range(batches):
        var total = Int64(0)
        for j in range(width):
            var i = batch * width + j
            var expected = Int64(7 * (i - 50)) + Int64(UInt32.max) - Int64(3 * i)
            total += expected
            assert_equal(values[i], expected)
            assert_equal(partials[i], total)
        assert_equal(answers[batch], total)
    Records.validate(F.fields(storage.copy(), 0), 0)
    var end = count * (2 if packed else 1)
    Records.validate(F.fields(storage.copy(), 0, end), 0)
    var beyond = False
    try:
        Records.validate(F.fields(storage.copy(), 1, end), 1)
    except:
        beyond = True
    assert_true(beyond)
    var tail = F.fields(storage.copy(), count - 1, 2 if packed else 1)
    Records.validate(tail, count - 1)
    assert_equal(tail.first.second.start, Int32(2 if packed else 1))
    assert_equal(tail.second.second.start, Int32(3 if packed else 1))
    for start in [-1, 1 if packed else -2, Int(Int32.max)]:
        var rejected = False
        try:
            _ = F.fields(storage.copy(), 1, start)
        except:
            rejected = True
        assert_true(rejected)
    var short = rows.copy()
    short.second.second.stop -= 1
    var rejected = False
    try:
        Records.validate(short, count)
    except:
        rejected = True
    assert_true(rejected)


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("record fields require an accelerator")
    # Create the two physical fixtures explicitly. Neither consumer
    # performs repacking, and the packed input aliases only other reads.
    var a = ctx.enqueue_create_host_buffer[.int32](count)
    var b = ctx.enqueue_create_host_buffer[.uint32](count)
    var c = ctx.enqueue_create_host_buffer[.int32](2 * count)
    var x = TileTensor(a, row_major(count))
    var y = TileTensor(b, row_major(count))
    var xy = TileTensor(c, row_major(2 * count))
    var uy = xy.bitcast[.uint32]()
    for i in range(count):
        x[i] = Int32(i - 50)
        y[i] = UInt32.max - UInt32(3 * i)
        xy[2 * i] = x[i]
        uy[2 * i + 1] = y[i]
    var first = ctx.enqueue_create_buffer[.int32](count)
    var second = ctx.enqueue_create_buffer[.uint32](count)
    var records = ctx.enqueue_create_buffer[.int32](2 * count)
    assert_equal(4 * len(c), 792)
    assert_equal(4 * (len(a) + len(b)), 792)
    ctx.enqueue_copy(first, a)
    ctx.enqueue_copy(second, b)
    ctx.enqueue_copy(records, c)
    var packed = TileTensor(records, row_major(2 * count)).as_imm()
    comptime Packed = _PackedFields[.int32, .uint32, Layout, type_of(packed).origin]
    check[Packed, True](ctx, packed)
    var left = TileTensor(first, row_major(count)).as_imm()
    var right = TileTensor(second, row_major(count)).as_imm()
    comptime Columns = _Columns[
        _TensorBinding[.int32, Layout, type_of(left).origin],
        _TensorBinding[.uint32, Layout, type_of(right).origin],
    ]
    check[Columns, False](ctx, (left, right))
