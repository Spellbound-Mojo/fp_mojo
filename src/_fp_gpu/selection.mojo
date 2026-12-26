"""Queue typed selection over validated independent device sources."""

from max.gpu import global_idx, thread_idx, grid_dim, WARP_SIZE
from max.gpu.host import DeviceBuffer, DeviceContext
from max.gpu.primitives import warp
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
from ._binding import _DeviceBinding, _TensorBinding, _LaunchPair, _LaunchRef, _require_extent
from ._indexed_reduction import _ReductionSchedule, _enqueue_reduction_levels, _reduction_storage_fits
from fp.iteration._views import _Pointwise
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


def _selected_contribution[T: Movable & Deinitable, R: _SelectionRule](
    rule: R, var item: T,
) -> Int64:
    comptime assert T == Scalar[R.Input]
    var value = rebind_var[Scalar[R.Input]](item^)
    return _contribution[False](rule, value, rule.matches(value))


struct _ContributionBinding[
    B: _DeviceBinding, A: DevicePassable & Copyable & Deinitable,
    R: _SelectionRule, bind_rule: def(A) thin -> R, source_origin: ImmOrigin, rule_origin: ImmOrigin,
](_DeviceBinding):
    comptime Args = _LaunchPair[
        _LaunchRef[Self.B.Args, Self.source_origin], _LaunchRef[Self.A, Self.rule_origin]
    ]
    # Keep the existing callback's native A signature. MAX checks recursive
    # field encoding at enqueue; no host descriptor is reinterpreted here.
    comptime DeviceArgs = _LaunchPair[Self.B.DeviceArgs, Self.A]
    comptime View = _Pointwise[
        Self.B.View, Int64, Self.R, _selected_contribution[Self.B.View.Element, Self.R]
    ]

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        Self.B.validate(args.first.value[], n)

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        return Self.View(Self.B.bind(args.first, n), Self.bind_rule(args.second))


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


def _local_prefixes[
    B: _DeviceBinding, op: Operation, A: DevicePassable & Copyable & Deinitable,
    R: _SelectionRule, bind: def(A) thin -> R,
](
    inputs: B.DeviceArgs, scratch: _Buffer[.int64], answer: _Buffer[.int64],
    args: A, count: Int32, source: Int32, previous: Int32, target: Int32,
):
    comptime assert is_gpu() and WARP_SIZE == 32 and op != .total
    comptime assert scratch.flat_rank == 1 and answer.flat_rank == 1
    comptime assert B.View.Element == Scalar[R.Input]
    var i = global_idx.x
    var x = Int64(0)
    if i < Int(count):
        if source < 0:
            var rule = bind(args)
            var view = B.bind(inputs, count)
            var item = rebind_var[Scalar[R.Input]](view._read(i))
            x = _contribution[_SelectionPlan[op, R.Input, R.Output].Rank](rule, item, rule.matches(item))
        else:
            # The last active lane holds the previous group's aggregate.
            var end = min((i + 1) * WARP_SIZE, Int(previous))
            x = scratch[Int(source) + end - 1]
    # All lanes participate. Inputs past the last valid item contribute zero.
    comptime for level in range(5):
        comptime distance = 1 << level
        var earlier = warp.shuffle_up(x, UInt32(distance))
        if thread_idx.x >= distance:
            x += earlier
    if i < Int(count):
        scratch[Int(target) + i] = x
    if grid_dim.x == 1 and thread_idx.x == WARP_SIZE - 1:
        answer[0] = x


def _distribute[
    B: _DeviceBinding, op: Operation, A: DevicePassable & Copyable & Deinitable,
    R: _SelectionRule, bind: def(A) thin -> R,
](
    inputs: B.DeviceArgs, scratch: _Buffer[.int64],
    output: _Buffer[_SelectionPlan[op, R.Input, R.Output].Written],
    args: A, count: Int32, start: Int32,
):
    comptime assert is_gpu() and op != .total
    comptime assert scratch.flat_rank == 1 and output.flat_rank == 1
    comptime assert B.View.Element == Scalar[R.Input]
    var i = global_idx.x
    if i < Int(count):
        var at = Int(start) + i
        var value = scratch[at]
        var group = i // WARP_SIZE
        if group > 0:
            # The previous parent contains all earlier groups, in order.
            value += scratch[Int(start) + Int(count) + group - 1]
        if start > 0:
            scratch[at] = value
        else:
            # Mojo 1.3 needs the output element equality restated in
            # each branch of this compile-time choice of tensor type.
            comptime Plan = _SelectionPlan[op, R.Input, R.Output]
            comptime if Plan.Rank:
                var view = B.bind(inputs, count)
                var result = bind(args).selected(rebind_var[Scalar[R.Input]](view._read(i)))
                if result:
                    output[Int(value) - 1] = rebind[Scalar[Plan.Written]](result.value())
            else:
                output[i] = rebind[Scalar[Plan.Written]](value)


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

        comptime if Self.op == .total:
            comptime Contribution = _ContributionBinding[
                B, A, R, bind, origin_of(inputs), origin_of(args)
            ]
            var operands = _LaunchPair(
                _LaunchRef(ImmPointer(to=inputs)), _LaunchRef(ImmPointer(to=args))
            )
            comptime assert Self.Schedule == _ReductionSchedule
            _enqueue_reduction_levels[_SumCodec, Contribution](
                ctx, operands, self.scratch, self.answer, rebind[_ReductionSchedule](layout)
            )
        else:
            var scratch = TileTensor(self.scratch, row_major(len(self.scratch)))
            var answer = TileTensor(self.answer, row_major(len(self.answer)))
            for i in range(len(layout)):
                ref level = layout.levels[i]
                ctx.enqueue_function[_local_prefixes[B, Self.op, A, R, bind]](
                    inputs, scratch, answer, args, Int32(level.count), Int32(level.source),
                    Int32(level.previous), Int32(level.target),
                    grid_dim=level.groups, block_dim=WARP_SIZE,
                )
        comptime if Self.Plan.HasVector:
            var scratch = TileTensor(self.scratch, row_major(len(self.scratch)))
            var output = TileTensor(self.output, row_major(len(self.output)))
            # The root already holds global prefixes. For a single warp
            # the root is also the leaf and must emit the final output.
            for i in range(max(0, len(layout) - 2), -1, -1):
                ref level = layout.levels[i]
                ctx.enqueue_function[_distribute[B, Self.op, A, R, bind]](
                    inputs, scratch, output, args, Int32(level.count), Int32(level.target),
                    grid_dim=ceildiv(level.count, 128), block_dim=128,
                )
