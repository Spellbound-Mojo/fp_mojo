"""An additional monoid uses the shared executor without changing its sources."""

from max.gpu import global_idx, lane_id, WARP_SIZE
from max.gpu.host import DeviceContext
from layout import MutTileTensor, TileTensor, row_major
from std.testing import assert_equal, assert_true
from std.memory import ImmPointer
from fp.algebra import BoolAllMonoid, SIMDSumMonoid
from fp.arrays import ParallelMonoid
from _fp_gpu._reduction import _ScalarCodec, _PermutableAddition
from fp.algebra.monoids import _ExactSum
from support.codecs import _BooleanCodec, _ProductCodec
from _fp_gpu._collectives import _ordered_reduce
from _fp_gpu._binding import _DeviceBinding, _MappedBinding, _TensorBinding
from _fp_gpu._indexed_reduction import _ReductionSchedule, _enqueue_reduction
from fp.iteration._views import _Pointwise, _Stride


struct AllExecution(ParallelMonoid):
    comptime Algebra = BoolAllMonoid


comptime AllCodec = _BooleanCodec[AllExecution, .uint32]


comptime Layout = row_major[5]()


def reduce_groups(
    output: MutTileTensor[.uint32, type_of(Layout), MutUnsafeUntrackedOrigin],
    count: Int32, rejected: Int32,
):
    comptime assert output.flat_rank == 1
    var i = global_idx.x
    var x = BoolAllMonoid.empty()
    if i < Int(count):
        x = i != Int(rejected)
    var result = _ordered_reduce[AllCodec](AllCodec.encode(x))
    if lane_id() == 0:
        output[i // WARP_SIZE] = result[0]


def admitted(rejected: Int32, var position: Int) -> Bool:
    return position != Int(rejected)


struct AllSource(_DeviceBinding):
    comptime Args = Int32
    comptime View = _Pointwise[_Stride, Bool, Int32, admitted]

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        # Every Int32 operand is valid; the shared executor checks active size.
        pass

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        return Self.View(_Stride(0, Int(n), 1), args)


struct CountExecution(ParallelMonoid):
    # At most 2**30 positions, each contributing zero or one.
    comptime Algebra = SIMDSumMonoid[.uint32, 1]


comptime Count = _ScalarCodec[CountExecution, .uint32]
comptime Statistics = _ProductCodec[AllCodec, Count]




def unit(one: UInt32) -> UInt32:
    return one


def counted(one: UInt32, var accepted: Bool) -> Statistics.Execution.Algebra.Value:
    return (accepted, one if accepted else UInt32(0))


def product(ctx: DeviceContext) raises:
    comptime capacity = 32769
    comptime width = Statistics.Size
    var scratch = ctx.enqueue_create_buffer[.uint32](_ReductionSchedule(capacity).rows * width)
    var answer = ctx.enqueue_create_buffer[.uint32](width)
    var one = UInt32(1)
    for n in [1, 31, 32, 33, 1025, capacity]:
        for rejected in [-1, 0, n - 1, n]:
            var position = Int32(rejected)
            comptime Source = _MappedBinding[
                AllSource, UInt32, UInt32, Statistics.Execution.Algebra.Value, unit, counted,
                origin_of(position), origin_of(one),
            ]
            var args = Source.operands(ImmPointer(to=position), ImmPointer(to=one))
            _enqueue_reduction[Statistics, Source](ctx, args, scratch, answer, n)
            ctx.synchronize()
            with answer.map_to_host() as mapped:
                var result = TileTensor(mapped, row_major[width]())
                var lost = Int(0 <= rejected < n)
                var actual = Statistics.decode([result[0], result[1]])
                assert_equal(actual, (lost == 0, UInt32(n - lost)))


def multilevel(ctx: DeviceContext) raises:
    comptime capacity = 32769
    var scratch = ctx.enqueue_create_buffer[.uint32](_ReductionSchedule(capacity).rows + 2)
    var answer = ctx.enqueue_create_buffer[.uint32](2)
    for n in [1, 31, 32, 33, 1023, 1024, 1025, capacity]:
        for rejected in [-1, 0, n // 2, n - 1, n]:
            scratch.enqueue_fill(UInt32(91))
            answer.enqueue_fill(UInt32(91))
            _enqueue_reduction[AllCodec, AllSource](ctx, Int32(rejected), scratch, answer, n)
            ctx.synchronize()
            with answer.map_to_host() as mapped:
                var result = TileTensor(mapped, row_major[2]())
                assert_equal(result[0], UInt32(not (0 <= rejected < n)))
                assert_equal(result[1], UInt32(91))
            with scratch.map_to_host() as mapped:
                var rows = TileTensor(mapped, row_major(len(scratch)))
                for i in range(_ReductionSchedule(n).rows, len(scratch)):
                    assert_equal(rows[i], UInt32(91))
    # Empty admission and physical capacity fail before either output changes.
    var short = ctx.enqueue_create_buffer[.uint32](1)
    short.enqueue_fill(UInt32(91))
    answer.enqueue_fill(UInt32(91))
    for n in [0, -1, (1 << 30) + 1, 33]:
        var failed = False
        try:
            _enqueue_reduction[AllCodec, AllSource](ctx, Int32(-1), short, answer, n)
        except:
            failed = True
        assert_true(failed)
    ctx.synchronize()
    with answer.map_to_host() as mapped:
        var result = TileTensor(mapped, row_major[2]())
        assert_equal(result[0], UInt32(91))
        assert_equal(result[1], UInt32(91))
    with short.map_to_host() as mapped:
        var result = TileTensor(mapped, row_major[1]())
        assert_equal(result[0], UInt32(91))


def exact_rows[dtype: DType, n: Int = 1025](ctx: DeviceContext) raises:
    # Bound every subset, including the partial row at each level.
    comptime assert Int(Scalar[dtype](n)) == n
    comptime C = _ScalarCodec[_ExactSum[dtype], dtype]
    var layout = row_major(n)
    var inputs = ctx.enqueue_create_buffer[dtype](n)
    var plan = _ReductionSchedule(n)
    var scratch = ctx.enqueue_create_buffer[dtype](plan.rows + 1)
    var answer = ctx.enqueue_create_buffer[dtype](2)
    inputs.enqueue_fill(Scalar[dtype](1))
    scratch.enqueue_fill(Scalar[dtype](91))
    answer.enqueue_fill(Scalar[dtype](91))
    var source = TileTensor(inputs, layout).as_imm()
    comptime B = _TensorBinding[dtype, type_of(layout), type_of(source).origin]
    _enqueue_reduction[C, B](ctx, source, scratch, answer, n)
    ctx.synchronize()
    with answer.map_to_host() as mapped:
        var result = TileTensor(mapped, row_major[2]())
        assert_equal(result[0], Scalar[dtype](n))
        assert_equal(result[1], Scalar[dtype](91))
    with scratch.map_to_host() as mapped:
        var rows = TileTensor(mapped, row_major(len(scratch)))
        var span = 1
        for i in range(len(plan) - 1):
            ref level = plan.levels[i]
            span *= WARP_SIZE
            for j in range(level.groups):
                assert_equal(rows[level.target + j], Scalar[dtype](min(span, n - j * span)))
        assert_equal(rows[plan.rows], Scalar[dtype](91))


def main() raises:
    # Admission is a property of the algebra and its encoded numerical domain.
    comptime assert not _PermutableAddition[Count]
    comptime assert not _PermutableAddition[Statistics]
    comptime assert _PermutableAddition[_ScalarCodec[_ExactSum[.uint32], .uint32]]
    comptime assert not _PermutableAddition[_ScalarCodec[_ExactSum[.float32], .float32]]
    assert_equal(AllCodec.decode(AllCodec.encode(BoolAllMonoid.empty())), True)
    assert_equal(AllCodec.decode(AllCodec.encode(False)), False)
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("ordered lane reduction requires a GPU")
    var output = ctx.enqueue_create_buffer[.uint32](5)
    for count in [0, 1, 31, 32, 33, 63, 64, 65, 127, 128]:
        for rejected in [-1, 0, 31, 32, 63, 64, 127]:
            output.enqueue_fill(UInt32(91))
            # Four warps in one block catch a thread-index/lane-index mixup.
            ctx.enqueue_function[reduce_groups](
                TileTensor(output, Layout), Int32(count), Int32(rejected),
                grid_dim=1, block_dim=128,
            )
            ctx.synchronize()
            with output.map_to_host() as mapped:
                var result = TileTensor(mapped, Layout)
                comptime assert result.flat_rank == 1
                for group in range(4):
                    var excluded = group * 32 <= rejected < min((group + 1) * 32, count)
                    assert_equal(result[group], UInt32(not excluded))
                assert_equal(result[4], UInt32(91))
    multilevel(ctx)
    product(ctx)
    exact_rows[.uint32](ctx)
    exact_rows[.int16](ctx)
    exact_rows[.int8, 65](ctx)
    exact_rows[.uint8, 65](ctx)
    exact_rows[.uint16](ctx)
    exact_rows[.int32](ctx)
    exact_rows[.int64](ctx)
    exact_rows[.uint64](ctx)
