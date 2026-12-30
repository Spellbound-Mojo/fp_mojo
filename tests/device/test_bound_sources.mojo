"""Test-defined sources use the same reduction, scan and compaction executors."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceBuffer, DeviceContext
from std.builtin.device_passable import DevicePassable, DeviceTypeEncoder
from std.memory import ArcPointer, ImmPointer, MutOpaquePointer
from std.testing import assert_equal, assert_true
from fp.iteration._views import _Stride, _Reindexed
from support.views import _MapView, _gather_view
from fp.iteration._lanes import Above, _Keep
from support.lanes import _Minimum, _AtWidth, _matching
from fp.iteration._selection import _Rule
from fp.iteration._selection_plan import _SelectionOutput as Operation
from _fp_gpu._binding import _DeviceBinding, _BoundUnary, _TensorBinding, _ValueCapture
from _fp_gpu.selection import Workspace
from fp_gpu import resident


def narrow(var value: Int) -> Int32:
    return Int32(value)


struct Generated(_DeviceBinding):
    comptime Args = SIMD[.int32, 2]
    comptime View = _MapView[_Stride, Int32, narrow]

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        if n < 0 or n > Int(args[1]) or Int(args[0]) + n > Int(Int32.max):
            raise Error("invalid generated domain")

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        return Self.View(_Stride(Int(args[0]), Int(n), 1))


struct Gathered(_DeviceBinding):
    # The positions are generated immutable integers, not a mutable device
    # buffer whose host mirror might have become stale after validation.
    comptime Args = SIMD[.int32, 4]
    comptime View = _Reindexed[Generated.View, _Stride]

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        var source_args = Generated.Args(args[0], args[1])
        Generated.validate(source_args, Int(args[1]))
        if n < 0 or n > 1 << 30:
            raise Error("invalid gathered domain")
        # Int32 operands and this length bound make index arithmetic fit Int.
        # Reuse the canonical domain check, including descending positions.
        _ = _gather_view(
            Generated.bind(source_args, args[1]), _Stride(Int(args[2]), n, Int(args[3]))
        )

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        return Self.View(
            Generated.bind(Generated.Args(args[0], args[1]), args[1]),
            _Stride(Int(args[2]), Int(n), Int(args[3])),
        )


comptime Rule = _Rule[Above[.int32], _Keep[.int32]]


def qualify(cutoff: Int32) -> Rule:
    return _matching(Above(cutoff))


def exercise[B: _DeviceBinding, op: Operation](
    ctx: DeviceContext, mut work: Workspace[op, .int32], args: B.Args,
    n: Int, start: Int, step: Int,
) raises:
    for cutoff in [-3, n // 2, Int(Int32.max)]:
        var expected = List[Int64](length=work.capacity + 2, fill=91)
        var total = Int64(0)
        var written = 0
        for i in range(n):
            var value = start + i * step
            if value > cutoff:
                comptime if Workspace[op, .int32].Plan.Rank:
                    expected[written] = Int64(value)
                    written += 1
                    total += 1
                else:
                    total += Int64(value)
            comptime if op == .scan:
                expected[i] = total
        work.answer.enqueue_fill(Int64(91))
        work.scratch.enqueue_fill(Int64(91))
        comptime if Workspace[op, .int32].Plan.HasVector:
            work.output.enqueue_fill(Scalar[Workspace[op, .int32].Written](91))
        work._enqueue_bound[B, Int32, Rule, qualify](ctx, args, Int32(cutoff), n)
        ctx.synchronize()
        with work.answer.map_to_host() as mapped:
            var answer = TileTensor(mapped, row_major(len(work.answer)))
            assert_equal(answer[0], total)
            assert_equal(answer[1], Int64(91))
        with work.scratch.map_to_host() as mapped:
            var rows = TileTensor(mapped, row_major(len(work.scratch)))
            var active = Workspace[op, .int32].schedule(n).rows
            for i in range(active, len(work.scratch)):
                assert_equal(rows[i], Int64(91))
            if cutoff == Int(Int32.max):
                for i in range(active):
                    assert_equal(rows[i], Int64(91))
        comptime if Workspace[op, .int32].Plan.HasVector:
            with work.output.map_to_host() as mapped:
                var result = TileTensor(mapped, row_major(len(work.output)))
                for i in range(len(expected)):
                    assert_equal(Int64(result[i]), expected[i])


def reuse[op: Operation](ctx: DeviceContext) raises:
    comptime capacity = 32769
    comptime Work = Workspace[op, .int32]
    var work = Work.allocate(
        ctx, capacity, min_answer=2, min_output=capacity + 2,
        min_scratch=Work.schedule(capacity).rows + 2,
    )
    for n in [1, 31, 32, 33, 1023, 1024, 1025, capacity, 33]:
        exercise[Generated, op](ctx, work, Generated.Args(-7, Int32(capacity)), n, -7, 1)
        exercise[Gathered, op](ctx, work, Gathered.Args(-9, Int32(2 * n), Int32(2 * n - 1), -2),
                               n, 2 * n - 10, -2)


def untouched(buffer: DeviceBuffer[.int64]) raises:
    with buffer.map_to_host() as mapped:
        var values = TileTensor(mapped, row_major(len(buffer)))
        for i in range(len(buffer)):
            assert_equal(values[i], Int64(91))


def rejected(ctx: DeviceContext) raises:
    var work = Workspace[.scan, .int32].allocate(ctx, 33)
    work.answer.enqueue_fill(Int64(91))
    work.scratch.enqueue_fill(Int64(91))
    rebind[DeviceBuffer[.int64]](work.output).enqueue_fill(Int64(91))
    # Source validation precedes proofs that skip every source read.
    for cutoff in [0, Int(Int32.max)]:
        for args in [Gathered.Args(0, 33, 33, 1), Gathered.Args(0, 33, -1, 1),
                     Gathered.Args(Int32.max, 33, 0, 1)]:
            var failed = False
            try:
                work._enqueue_bound[Gathered, Int32, Rule, qualify](ctx, args, Int32(cutoff), 33)
            except:
                failed = True
            assert_true(failed)
        for n in [0, -1, 33, 34]:
            var failed = False
            try:
                work._enqueue_bound[Generated, Int32, Rule, qualify](
                    ctx, Generated.Args(0, 32), Int32(cutoff), n
                )
            except:
                failed = True
            assert_true(failed)
    ctx.synchronize()
    untouched(work.answer)
    untouched(work.scratch)
    untouched(rebind[DeviceBuffer[.int64]](work.output))


@fieldwise_init
struct Counted(Copyable, DevicePassable):
    # A real host owner with an unrelated native device representation.
    # Only the start crosses the launch boundary; the counter never does.
    comptime device_type = Int64
    var start: Int64
    var events: ArcPointer[SIMD[.int64, 2]]

    def __init__(out self, *, copy: Self):
        self.start = copy.start
        self.events = copy.events.copy()
        self.events[][0] += 1

    def __deinit__(deinit self):
        self.events[][1] += 1

    def _to_device_type(self, mut encoder: Some[DeviceTypeEncoder], target: MutOpaquePointer[_]):
        self.start._to_device_type(encoder, target)


struct OwnedSource(_DeviceBinding):
    comptime Args = Counted
    comptime View = Generated.View

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        if args.start < Int64(Int32.min) or args.start > Int64(Int32.max):
            raise Error("invalid owned source start")
        Generated.validate(Generated.Args(Int32(args.start), Int32(n)), n)

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        return Generated.bind(Generated.Args(Int32(args), n), n)


def ownership(ctx: DeviceContext, events: ArcPointer[SIMD[.int64, 2]]) raises:
    comptime assert not OwnedSource.Direct
    var args = Counted(Int64(-7), events.copy())
    var work = Workspace[.total, .int32].allocate(ctx, 33, min_answer=2, min_scratch=4)
    exercise[OwnedSource, .total](ctx, work, args, 33, -7, 1)
    assert_equal(events[], SIMD[.int64, 2](0, 0))
    _ = args^


@fieldwise_init
struct ThresholdValue(Movable):
    var value: Int32


@fieldwise_init
struct Threshold[owned_native: Bool](Copyable, DevicePassable):
    # Preserve the existing callback ABI even when its encodable type is a
    # native scalar. Aggregating operands must not require A.device_type == A.
    comptime device_type = ThresholdValue if Self.owned_native else Int32
    var value: Int32

    def _to_device_type(self, mut encoder: Some[DeviceTypeEncoder], target: MutOpaquePointer[_]):
        comptime if Self.owned_native:
            encoder.encode_fields[Self.device_type](self, target)
        else:
            self.value._to_device_type(encoder, target)


def threshold[owned_native: Bool](args: Threshold[owned_native]) -> Rule:
    return qualify(args.value)


def callback_operands[op: Operation, owned_native: Bool](ctx: DeviceContext) raises:
    comptime assert not conforms_to(ThresholdValue, Copyable)
    var inputs = ctx.enqueue_create_buffer[.int32](33)
    inputs.enqueue_fill(Int32(7))
    var work = Workspace[op, .int32].allocate(ctx, 33)
    for cutoff in [6, 8]:
        var source_view = resident(inputs)
        work._enqueue_bound[type_of(source_view).B, Threshold[owned_native], Rule, threshold[owned_native]](
            ctx, source_view^._take(), Threshold[owned_native](Int32(cutoff)), 33
        )
        ctx.synchronize()
        with work.answer.map_to_host() as mapped:
            var result = TileTensor(mapped, row_major[1]())
            var unit = 1 if Workspace[op, .int32].Plan.Rank else 7
            assert_equal(result[0], Int64(33 * unit if cutoff == 6 else 0))


comptime Capped = _AtWidth[_Minimum[.int32], 1]


def cap(limit: Int32) -> Capped:
    return Capped(_Minimum(limit))


def captured_tensor(ctx: DeviceContext) raises:
    # A mapped source feeds both an ordered reduction and stable compaction.
    # Reuse the launch shape and vary both the bound value and the tensor.
    comptime n = 33
    var work = Workspace[.total, .int32].allocate(ctx, n + 1)
    var compact = Workspace[.compact, .int32].allocate(ctx, n)
    var input = ctx.enqueue_create_buffer[.int32](n)
    var layout = row_major(n)
    var values = TileTensor(input, layout).as_imm()
    comptime Tensor = _TensorBinding[.int32, type_of(layout), type_of(values).origin]
    for value in [7, 3]:
        input.enqueue_fill(Int32(value))
        for cap_value in [5, 2, 9]:
            var limit = Int32(cap_value)
            comptime Source = _BoundUnary[
                Tensor, Int32, Capped, cap,
                origin_of(values), origin_of(limit),
            ]
            comptime assert Source.Direct
            comptime assert _ValueCapture[Source]
            var args = Source.operands(ImmPointer(to=values), ImmPointer(to=limit))
            work._enqueue_bound[Source, Int32, Rule, qualify](ctx, args, Int32(0), n)
            compact._enqueue_bound[Source, Int32, Rule, qualify](ctx, args, Int32(4), n)
            ctx.synchronize()
            var expected = min(cap_value, value)
            with work.answer.map_to_host() as host:
                assert_equal(TileTensor(host, row_major[1]())[0], Int64(n * expected))
            with compact.answer.map_to_host() as host:
                assert_equal(TileTensor(host, row_major[1]())[0], Int64(n if expected > 4 else 0))
            if expected > 4:
                with rebind[DeviceBuffer[DType.int32]](compact.output).map_to_host() as host:
                    var output = TileTensor(host, row_major(n))
                    for i in range(n):
                        assert_equal(output[i], Int32(expected))

            # Capacity suffices but the underlying source is too short.
            # Validation must still precede the known-empty shortcut.
            var failed = False
            try:
                work._enqueue_bound[Source, Int32, Rule, qualify](ctx, args, Int32.max, n + 1)
            except:
                failed = True
            assert_true(failed)


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("bound source tests require a GPU")
    captured_tensor(ctx)
    reuse[.count](ctx)
    reuse[.total](ctx)
    reuse[.scan](ctx)
    reuse[.compact](ctx)
    rejected(ctx)
    var events = ArcPointer(SIMD[.int64, 2](0, 0))
    ownership(ctx, events)
    assert_equal(events[], SIMD[.int64, 2](0, 1))
    comptime for i in range(2):
        callback_operands[.count, Bool(i)](ctx)
        callback_operands[.total, Bool(i)](ctx)
        callback_operands[.scan, Bool(i)](ctx)
        callback_operands[.compact, Bool(i)](ctx)
    print("bound device sources: ok")
