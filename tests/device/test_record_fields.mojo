"""Read the same typed rows through two columns or an interleaved tensor."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.memory import ImmPointer
from std.testing import assert_equal, assert_true
from _fp_gpu._batch import _BatchPair
from _fp_gpu._records import _RecordLayout, _PackedFields, _Columns
from _fp_gpu._binding import _TensorBinding, _MappedBinding
from _fp_gpu._materialize import _enqueue_into
from _fp_gpu._prefix import _PrefixSchedule, _enqueue_prefix
from _fp_gpu._reduction import _SumCodec


comptime Row = Tuple[Int32, UInt32]


def rebuild[F: _RecordLayout](var x: F.Left.View.Element, var y: F.Right.View.Element) -> Row:
    # Mojo checks the callback against the associated types before specialization.
    comptime assert F.Left.View.Element == Int32 and F.Right.View.Element == UInt32
    return (rebind_var[Int32](x^), rebind_var[UInt32](y^))


def capture(x: Int64) -> Int64:
    return x


def project(weight: Int64, var row: Row) -> Int64:
    return weight * Int64(row[0]) + Int64(row[1])


comptime batches = 3
comptime width = 33
comptime count = batches * width
comptime Layout = type_of(row_major(1))


def check[F: _RecordLayout, packed: Bool](ctx: DeviceContext, storage: F.Storage) raises:
    comptime Records = _BatchPair[F.Left, F.Right, Row, rebuild[F]]
    var rows = F.fields(storage.copy(), count)
    var weight = Int64(7)
    comptime B = _MappedBinding[
        Records, Int64, Int64, Int64, capture, project, origin_of(rows), origin_of(weight),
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
