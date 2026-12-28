"""Reuse device ranks while preserving a different projected scalar type."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceBuffer, DeviceContext
from fp.iteration._selection_plan import _SelectionOutput as Operation
from std.testing import assert_equal
from fp.callables import Unary
from fp.iteration._selection import _Greater, _LaneOp, _Rule, _Guarded, _guarded
from _fp_gpu.selection import Workspace


@fieldwise_init
struct Half(_LaneOp):
    comptime Input = DType.int32
    comptime Output = DType.float32
    comptime Total = True

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.cast[Self.Output]() / 2


comptime Rule = _Rule[_Greater[.int32], Half]


def qualify(cutoff: Int32) -> Rule:
    return _Rule(_Greater(cutoff), Half())


@fieldwise_init
struct Above(Unary, Copyable):
    comptime Arg = Int32
    comptime Out = Bool
    var cutoff: Int32

    def call(self, var arg: Int32) -> Bool:
        return arg > self.cutoff


@fieldwise_init
struct Scale(Unary, Copyable):
    comptime Arg = Int32
    comptime Out = Float32
    var factor: Float32

    def call(self, var arg: Int32) -> Float32:
        return self.factor * Float32(arg)


def scalar_rule(cutoff: Int32) -> _Guarded[Above, Scale]:
    return _guarded(Above(cutoff), Scale(0.5))


def check[scalar: Bool](ctx: DeviceContext, capacity: Int) raises:
    comptime Work = Workspace[.compact, .int32, .float32]
    var work = Work.allocate(ctx, capacity, min_output=capacity + 2)
    comptime assert Work.Written == .float32
    var host = ctx.enqueue_create_host_buffer[DType.int32](capacity)
    var inputs = ctx.enqueue_create_buffer[DType.int32](capacity)
    var values = TileTensor(host, row_major(capacity))
    for i in range(capacity):
        values[i] = Int32(i % 11 - 5)
    ctx.enqueue_copy(inputs, host)
    for n in [capacity, 1, 31, 32, 33, 127, 128, 129, capacity]:
        if n > capacity:
            continue
        # Proved empty, ordinary miss, partial and full membership.
        for cutoff in [2147483647, 6, -1, -6]:
            var expected = List[Float32](length=capacity + 2, fill=91.5)
            var count = 0
            for i in range(n):
                var x = i % 11 - 5
                if x > cutoff:
                    expected[count] = Float32(x) / 2
                    count += 1
            rebind[DeviceBuffer[DType.float32]](work.output).enqueue_fill(Float32(91.5))
            work.answer.enqueue_fill(Int64(92))
            comptime if scalar:
                work.enqueue[Int32, _Guarded[Above, Scale], scalar_rule](ctx, inputs, Int32(cutoff), n)
            else:
                work.enqueue[Int32, Rule, qualify](ctx, inputs, Int32(cutoff), n)
            ctx.synchronize()
            with work.answer.map_to_host() as mapped:
                var result = TileTensor(mapped, row_major[1]())
                assert_equal(result[0], Int64(count))
            with rebind[DeviceBuffer[DType.float32]](work.output).map_to_host() as mapped:
                var result = TileTensor(mapped, row_major(capacity + 2))
                for i in range(capacity + 2):
                    assert_equal(result[i], expected[i])


@fieldwise_init
struct Unsigned(_LaneOp):
    comptime Input = DType.int32
    comptime Output = DType.uint32
    comptime Total = True

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.cast[Self.Output]()


comptime UnsignedRule = _Rule[_Greater[.int32], Unsigned]


def unsigned(cutoff: Int32) -> UnsignedRule:
    return _Rule(_Greater(cutoff), Unsigned())


def arithmetic[op: Operation](ctx: DeviceContext) raises:
    comptime n = 1025
    var work = Workspace[op, .int32, .uint32].allocate(ctx, n, min_output=n + 1)
    var inputs = ctx.enqueue_create_buffer[DType.int32](n)
    inputs.enqueue_fill(Int32(-1))
    comptime if op == .scan:
        rebind[DeviceBuffer[DType.int64]](work.output).enqueue_fill(Int64(91))
    work.enqueue[Int32, UnsignedRule, unsigned](ctx, inputs, Int32(-2), n)
    ctx.synchronize()
    with work.answer.map_to_host() as mapped:
        var answer = TileTensor(mapped, row_major[1]())
        assert_equal(answer[0], Int64(n) * Int64(UInt32.max))
    comptime if op == .scan:
        with rebind[DeviceBuffer[DType.int64]](work.output).map_to_host() as mapped:
            var result = TileTensor(mapped, row_major(n + 1))
            for i in range(n):
                assert_equal(result[i], Int64(i + 1) * Int64(UInt32.max))
            assert_equal(result[n], Int64(91))


def main() raises:
    var ctx = DeviceContext()
    for capacity in [1, 31, 32, 33, 1023, 1024, 1025, 32769]:
        check[False](ctx, capacity)
        check[True](ctx, capacity)
    arithmetic[.total](ctx)
    arithmetic[.scan](ctx)
