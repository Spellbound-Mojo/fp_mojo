"""Reduce independently readable native values through a shared device plan."""

from max.gpu import global_idx, thread_idx, block_idx, grid_dim, WARP_SIZE
from max.gpu.host import DeviceBuffer, DeviceContext
from layout import MutTileTensor, TileTensor, row_major
from std.builtin.rebind import rebind_var
from std.sys.info import is_gpu
from fp.algebra._parallel import _check_parallel
from fp._internal.errors import _propagate_error
from fp.iteration._warp_plan import WarpPlan, _MaxPositions
from ._binding import _DeviceBinding
from ._reduction import _ReductionCodec, _ordered_reduce


comptime _ReductionSchedule = WarpPlan[WARP_SIZE, _MaxPositions, False]
comptime _Rows[dtype: DType] = MutTileTensor[
    dtype, type_of(row_major(Int(1))), MutUnsafeUntrackedOrigin
]


def _reduction_storage_fits[C: _ReductionCodec](
    rows: Int, scratch: Int, answer: Int,
) -> Bool:
    comptime assert C.Size > 0
    # Check multiplication before constructing the physical row extent.
    return (0 <= rows <= Int.max // C.Size and
            scratch >= max(1, rows * C.Size) and answer >= C.Size)


@inline(.always)
def _read_row[C: _ReductionCodec](mut words: C.Words, storage: _Rows[C.Word], row: Int):
    # Keep the associated word array in a native argument signature. Mojo 1.3
    # cannot index this associated alias as a kernel-local value.
    comptime assert storage.flat_rank == 1
    comptime for k in range(C.Size):
        words[k] = storage[row * C.Size + k]


@inline(.always)
def _write_row[C: _ReductionCodec](words: C.Words, storage: _Rows[C.Word], row: Int):
    comptime assert storage.flat_rank == 1
    comptime for k in range(C.Size):
        storage[row * C.Size + k] = words[k]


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
                _read_row[C](words, scratch, Int(source) + i)
        words = _ordered_reduce[C](words^)
        if thread_idx.x == 0:
            if grid_dim.x == 1:
                _write_row[C](words, answer, 0)
            else:
                _write_row[C](words, scratch, Int(target) + block_idx.x)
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
    var partials = TileTensor(scratch, row_major(len(scratch)))
    var result = TileTensor(answer, row_major(len(answer)))
    for i in range(len(plan)):
        ref level = plan.levels[i]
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
    if n <= 0 or n > _MaxPositions:
        raise Error("device reduction requires a nonempty input within capacity")
    B.validate(args, n)
    var plan = _ReductionSchedule(n)
    if not _reduction_storage_fits[C](plan.rows, len(scratch), len(answer)):
        raise Error("device reduction needs more scratch or answer storage")
    _enqueue_reduction_levels[C, B](ctx, args, scratch, answer, plan)
