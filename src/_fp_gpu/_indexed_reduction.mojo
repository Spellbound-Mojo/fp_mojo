"""Reduce independently readable native values through a shared device plan."""

from max.gpu import global_idx, thread_idx, block_idx, grid_dim, WARP_SIZE
from max.gpu.host import DeviceBuffer, DeviceContext
from layout import TileTensor, row_major
from std.builtin.rebind import downcast, rebind_var
from std.sys.info import CompilationTarget, is_gpu
from fp.algebra._parallel import _check_parallel
from fp._internal.errors import _propagate_error
from ._schedule import WarpPlan
from fp._internal.levels import _MaxPositions
from ._binding import _DeviceBinding, _ValueCapture
from ._reduction import _ReductionCodec, _PermutableAddition
from ._native_reduction import _enqueue_native_sum, _enqueue_stored_sum
from ._collectives import _ordered_reduce
from ._rows import _Rows, _read_row, _write_row, _row_storage_fits


comptime _ReductionSchedule = WarpPlan[False]


def _reduction_schedule(n: Int) raises -> _ReductionSchedule:
    if n <= 0 or n > _MaxPositions:
        raise Error("device reduction requires a nonempty input within capacity")
    return _ReductionSchedule(n)


def _reduce_groups[C: _ReductionCodec, B: _DeviceBinding](
    args: B.DeviceArgs, scratch: _Rows[C.Word], answer: _Rows[C.Word],
    count: Int32, source: Int32, target: Int32,
):
    comptime assert is_gpu() and WARP_SIZE == 32
    comptime assert scratch.flat_rank == 1 and answer.flat_rank == 1
    comptime assert B.View.Element == C.Execution.Algebra.Value
    _check_parallel[C.Execution]()
    # MAX requires a syntactically non-raising kernel. The admission gate
    # proves Never; the canonical native-error bridge eliminates that empty
    # error type without erasing or translating an inhabited error.
    var words: C.Words
    try:
        var i = global_idx.x
        words = C.encode(C.Execution.Algebra.empty())
        if i < Int(count):
            if source < 0:
                var view = B.bind(args, count)
                words = C.encode(rebind_var[C.Execution.Algebra.Value](view._read(i)))
            else:
                _read_row(words, scratch, Int(source) + i)
        words = _ordered_reduce[C](words^)
        if thread_idx.x == 0:
            if grid_dim.x == 1:
                _write_row(words, answer, 0)
            else:
                _write_row(words, scratch, Int(target) + block_idx.x)
    except error:
        comptime assert type_of(error) == Never
        _propagate_error[Never](error^)


def _enqueue_reduction_levels[C: _ReductionCodec, B: _DeviceBinding](
    ctx: DeviceContext, args: B.Args, scratch: DeviceBuffer[C.Word],
    answer: DeviceBuffer[C.Word], plan: _ReductionSchedule,
) raises:
    """Queue an already validated binding, numerical domain and storage.

    Workspaces with an existing validation order use this boundary after the
    shared physical-capacity check. Owners remain live through completion.
    """
    _check_parallel[C.Execution]()
    # This choice is made in the host submission function. On macOS
    # the pinned MAX rowwise closures produce invalid Metal calls at O0.
    # Keep MAX warp collectives there, including on stored levels.
    comptime use_rows = _PermutableAddition[C] and not CompilationTarget.is_macos()
    var partials = TileTensor(scratch, row_major(len(scratch)))
    var result = TileTensor(answer, row_major(len(answer)))
    for i in range(len(plan)):
        ref level = plan.levels[i]
        comptime if use_rows:
            if level.source >= 0:
                _enqueue_stored_sum[C](ctx, scratch, answer, level)
                continue
        comptime if use_rows and _ValueCapture[B]:
            comptime A = downcast[B.Args, ImplicitlyCopyable & RegisterPassable & Deinitable]
            _enqueue_native_sum[C, B](ctx, rebind[A](args), scratch, answer, level)
        else:
            ctx.enqueue_function[_reduce_groups[C, B]](
                args, partials, result, Int32(level.count), Int32(level.source), Int32(level.target),
                grid_dim=level.groups, block_dim=WARP_SIZE,
            )


def _enqueue_reduction[C: _ReductionCodec, B: _DeviceBinding](
    ctx: DeviceContext, args: B.Args, scratch: DeviceBuffer[C.Word],
    answer: DeviceBuffer[C.Word], n: Int,
) raises:
    """Validate and queue a nonempty source whose parallel domain is admitted."""
    _check_parallel[C.Execution]()
    var plan = _reduction_schedule(n)
    B.validate(args, n)
    if not _row_storage_fits[C.Size](plan.rows, len(scratch), len(answer)):
        raise Error("device reduction needs more scratch or answer storage")
    _enqueue_reduction_levels[C, B](ctx, args, scratch, answer, plan)
