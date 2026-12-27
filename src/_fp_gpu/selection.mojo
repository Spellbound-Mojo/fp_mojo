"""Queue typed selection over validated independent device sources."""

from max.gpu import global_idx, WARP_SIZE
from max.gpu.host import DeviceBuffer, DeviceContext
from layout import TileTensor, MutTileTensor, row_major
from std.memory import ImmPointer
from std.builtin.rebind import rebind_var
from std.builtin.device_passable import DevicePassable
from std.math import ceildiv
from std.sys.info import is_gpu
from fp.iteration._properties import _IntFacts
from fp.iteration._selection import _SelectionRule
from fp.iteration._exact_addition import _contribution
from fp.iteration._selection_plan import _SelectionOutput as Operation, _SelectionPlan
from fp.iteration._warp_plan import WarpPlan, _MaxPositions
from ._reduction import _ScalarCodec
from ._binding import _DeviceBinding, _TensorBinding, _MappedBinding, _require_extent
from ._prefix import _PrefixOutput, _PrefixRows, _PrefixSchedule, _enqueue_prefix_levels
from ._indexed_reduction import _Rows, _ReductionSchedule, _enqueue_reduction_levels, _reduction_storage_fits
from fp.algebra._parallel import _ParallelMonoid
from fp.algebra.monoids import SIMDSumMonoid


struct _ExactInt64Sum(_ParallelMonoid):
    """Regroup only after the consumer proves every partial sum fits Int64.

    Selection proves this with _ExactAddition and its active length; counts
    are bounded by the same plan. Merely having Int64 inputs is insufficient.
    """
    comptime Algebra = SIMDSumMonoid[.int64, 1]


# Runtime extents let one kernel serve different allocations and active lengths.
comptime _Layout = type_of(row_major(Int(1)))
comptime _Buffer[dtype: DType] = MutTileTensor[dtype, _Layout, MutAnyOrigin]


comptime _SumCodec = _ScalarCodec[_ExactInt64Sum, .int64]


def _selected_contribution[rank: Bool, T: Movable & Deinitable, R: _SelectionRule](
    rule: R, var item: T,
) -> Int64:
    comptime assert T == Scalar[R.Input]
    var value = rebind_var[Scalar[R.Input]](item^)
    return _contribution[rank](rule, value, rule.matches(value))


def _zero_prefix(output: _Buffer[.int64], count: Int32):
    comptime assert is_gpu() and output.flat_rank == 1
    var i = global_idx.x
    if i < Int(count):
        output[i] = 0


def _enqueue_zeros(ctx: DeviceContext, buffer: DeviceBuffer[.int64], n: Int) raises:
    # MAX fills the entire allocation. A reused buffer can have a live suffix.
    if n == len(buffer):
        buffer.enqueue_fill(Int64(0))
    elif n:
        ctx.enqueue_function[_zero_prefix](
            TileTensor(buffer, row_major(len(buffer))), Int32(n),
            grid_dim=ceildiv(n, 128), block_dim=128,
        )


comptime _Contributions[
    rank: Bool, B: _DeviceBinding, A: DevicePassable & Copyable & Deinitable,
    R: _SelectionRule, bind: def(A) thin -> R, src: ImmOrigin, arg: ImmOrigin,
] = _MappedBinding[
    B, A, R, Int64, bind, _selected_contribution[rank, B.View.Element, R], src, arg,
]


struct _Scatter[
    B: _DeviceBinding, A: DevicePassable & Copyable & Deinitable,
    R: _SelectionRule, bind: def(A) thin -> R, src: ImmOrigin, arg: ImmOrigin,
](_PrefixOutput):
    """Emit selected values at the zero-based rank of their inclusive count."""
    comptime Source = _Contributions[True, Self.B, Self.A, Self.R, Self.bind, Self.src, Self.arg]
    comptime Codec = _SumCodec
    comptime Written = Self.R.Output

    @staticmethod
    def write(
        args: Self.Source.DeviceArgs, output: _Rows[Self.Written],
        n: Int32, index: Int, words: Self.Codec.Words,
    ):
        comptime assert Self.B.View.Element == Scalar[Self.R.Input]
        comptime assert output.flat_rank == 1
        var view = Self.B.bind(args.first, n)
        var item = rebind_var[Scalar[Self.R.Input]](view._read(index))
        var result = Self.bind(args.second).selected(item)
        if result:
            output[Int(Self.Codec.decode(words)) - 1] = result.value()


@fieldwise_init
struct Workspace[op: Operation, dtype: DType, output_dtype: DType = dtype](Movable):
    """Own reusable device storage. The caller controls transfers and synchronization.

    Allocate for a capacity or move distinct buffers from the same context into
    the workspace. Keep the input and workspace alive until queued work finishes.
    """
    comptime Plan = _SelectionPlan[Self.op, Self.dtype, Self.output_dtype]
    comptime Schedule = WarpPlan[WARP_SIZE, _MaxPositions, Self.Plan.HasVector]
    comptime Written = Self.Plan.Written
    comptime Vector = DeviceBuffer[Self.Written] if Self.Plan.HasVector else type_of(None)
    var capacity: Int
    var scratch: DeviceBuffer[DType.int64]
    var answer: DeviceBuffer[DType.int64]
    var output: Self.Vector

    @staticmethod
    def _scratch_slots(schedule: Self.Schedule) -> Int:
        # A single-warp total never accesses scratch. Keep a valid tensor
        # argument even when there are no intermediate rows.
        return max(1, schedule.rows)

    @staticmethod
    def allocate(
        ctx: DeviceContext, capacity: Int, *,
        min_scratch: Int = 0, min_answer: Int = 1, min_output: Int = 0,
    ) raises -> Self:
        """Reserve at least the requested slots in each buffer used by this operation."""
        var rows = Self._scratch_slots(Self.schedule(capacity))
        var scratch = ctx.enqueue_create_buffer[DType.int64](max(rows, min_scratch))
        var answer = ctx.enqueue_create_buffer[DType.int64](max(1, min_answer))
        var output: Self.Vector
        comptime if Self.Plan.HasVector:
            output = ctx.enqueue_create_buffer[Self.Written](max(capacity, min_output))
        else:
            output = None
        return Self(capacity, scratch^, answer^, output^)

    @staticmethod
    def _check_size(n: Int) raises:
        if n <= 0 or n > _MaxPositions:
            raise Error("device selection requires a nonempty input within capacity")

    @staticmethod
    def schedule(n: Int) raises -> Self.Schedule:
        Self._check_size(n)
        return Self.Schedule(n)

    def enqueue[
        A: DevicePassable & Copyable & Deinitable,
        R: _SelectionRule, bind: def(A) thin -> R,
    ](
        mut self, ctx: DeviceContext, inputs: DeviceBuffer[Self.dtype], args: A, n: Int,
    ) raises:
        """Queue work on one stream. The caller owns synchronization.

        bind constructs the same pure rule from its operands on host and device.
        It must not read the device storage or depend on a thread's position.
        """
        # Reject empty/short buffers before constructing a native tensor.
        # The bound path repeats these pure checks through their shared owners.
        Self._check_size(n)
        _require_extent(n, min(self.capacity, len(inputs)))
        var values = TileTensor(inputs, row_major(len(inputs))).as_imm()
        comptime Source = _TensorBinding[Self.dtype, _Layout, type_of(values).origin]
        self._enqueue_bound[Source, A, R, bind](ctx, values, args, n)

    def _enqueue_bound[
        B: _DeviceBinding, A: DevicePassable & Copyable & Deinitable,
        R: _SelectionRule, bind: def(A) thin -> R,
    ](
        mut self, ctx: DeviceContext, inputs: B.Args, args: A, n: Int,
    ) raises:
        """Bind a validated independent source without changing the public adapter."""
        comptime assert R.Input == Self.dtype and R.Output == Self.output_dtype
        Self._check_size(n)
        _require_extent(n, self.capacity)
        comptime assert B.View.Element == Scalar[Self.dtype]
        B.validate(inputs, n)
        # A mutable buffer has no cached host bounds. Rebind the actual launch
        # operands on every submission, even when reusing the same workspace.
        var plan = Self.Plan(n, bind(args), _IntFacts.unknown())
        # Preserve physical capacity checks even when no levels will run.
        var layout = Self.Schedule(plan.length)
        if not _reduction_storage_fits[_SumCodec](layout.rows, len(self.scratch), len(self.answer)):
            raise Error("device selection needs more scratch or answer storage")
        comptime if Self.Plan.HasVector:
            plan.require_space(len(self.output))
        if not plan.needs_input:
            _enqueue_zeros(ctx, self.answer, 1)
            comptime if Self.Plan.WritesPrefixes:
                # Restate the conditional vector type at the MAX boundary.
                ref prefix = rebind[DeviceBuffer[DType.int64]](self.output)
                _enqueue_zeros(ctx, prefix, plan.zero_prefix())
            return

        comptime Contribution = _Contributions[
            Self.Plan.Rank, B, A, R, bind, origin_of(inputs), origin_of(args),
        ]
        var operands = Contribution.operands(ImmPointer(to=inputs), ImmPointer(to=args))
        comptime if Self.op == .total:
            comptime assert Self.Schedule == _ReductionSchedule
            _enqueue_reduction_levels[_SumCodec, Contribution](
                ctx, operands, self.scratch, self.answer, rebind[_ReductionSchedule](layout)
            )
        else:
            comptime assert Self.Schedule == _PrefixSchedule
            comptime Sink = (
                _Scatter[B, A, R, bind, origin_of(inputs), origin_of(args)]
                if Self.Plan.Rank else _PrefixRows[Contribution, _SumCodec]
            )
            # Restate the native descriptor types across this compile-time
            # choice of writer. Both paths share the launch and validation.
            _enqueue_prefix_levels[Sink, False, False](
                ctx, rebind[Sink.Source.Args](operands),
                rebind[DeviceBuffer[Sink.Codec.Word]](self.scratch),
                rebind[DeviceBuffer[Sink.Codec.Word]](self.answer),
                rebind[DeviceBuffer[Sink.Written]](self.output),
                rebind[_PrefixSchedule](layout), 1,
            )
