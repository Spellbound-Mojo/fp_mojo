"""Lower shared terminals to existing queued consumers on the caller's stream."""

from layout import MutTileTensor, TensorLayout
from layout.tensor_engine import TensorEngine
from max.gpu.host import DeviceBuffer, DeviceContext
from fp.arrays._expression import Expression
from fp.arrays._terminals import Count, Compact, Dense, Reduction, Prefix, Scan, _width
from fp.algebra._parallel import ParallelMonoid
from fp.callables.protocols import Unary
from _fp_gpu.selection import Operation
from _fp_gpu._binding import _DeviceBinding
from _fp_gpu._rows import _Rows
from _fp_gpu._value_codec import _ScalarWords, _ValueCodec
from ._expression import TensorExpr, TensorSelection, _Operands, _stages
from .arrays import _SelectionWorkspace
from .batching import Batch
from .algebra import enqueue_prefix, enqueue_reduce, enqueue_scan


@inline(.always)
def _require_device(ctx: DeviceContext) raises:
    # Tensor inputs and outputs remain on the supplied stream. Reject a
    # CPU context before any submission, including a proven fill.
    if ctx.api() == "cpu":
        raise Error("queued array execution requires an accelerator")


def enqueue[
    B: _DeviceBinding, P: Unary & Copyable, F: Unary & Copyable, T: Copyable & Deinitable,
    dtype: DType, result: DType, op: Operation,
](
    ctx: DeviceContext, job: TensorSelection[B, P, F], request: T,
    mut work: _SelectionWorkspace[op, dtype, result],
) raises where T == Count or T == Compact:
    """Queue count or stable compaction, including a device zero for empty input.

    Parameters:
        B: Binding for the resident input expression.
        P: Predicate for selecting positions.
        F: Projection for the matching values.
        T: Type of the terminal request.
        dtype: Input scalar type.
        result: Output scalar type.
        op: Operation supported by the workspace.

    Args:
        ctx: MAX context for the stream that owns all operands.
        job: The lazy expression to evaluate on this stream.
        request: Choose `Count()` for the length or `Compact()` for the values as well.
        work: Matching workspace kept live through completion.

    Raises:
        Error: The device, dimensions or storage are incompatible, or MAX cannot queue the work.
    """
    comptime assert T == Count or op == .compact, "compaction requires a compact workspace"
    _require_device(ctx)
    work._enqueue[
        B, _Operands[P, F], P, F, _stages[P, F],
        Operation.count if T == Count else Operation.compact, True,
    ](ctx, job._source._args, job._stages, len(job._source))


def enqueue[B: _DeviceBinding, dtype: DType, L: TensorLayout, E: TensorEngine](
    ctx: DeviceContext, job: Expression[TensorExpr[B]], request: Dense,
    output: MutTileTensor[dtype, L, _, Engine=E],
) raises:
    """Write a dense scalar expression without a transfer or synchronization."""
    enqueue[_ScalarWords[dtype]](ctx, job, request, output)


def enqueue[B: _DeviceBinding, L: TensorLayout, E: TensorEngine, //, C: _ValueCodec](
    ctx: DeviceContext, job: Expression[TensorExpr[B]], request: Dense,
    output: MutTileTensor[C.Word, L, _, Engine=E],
) raises:
    """Write a dense expression with a caller-selected lossless row encoding."""
    _require_device(ctx)
    job._binding.enqueue_rows[C](ctx, output)


def enqueue[B: _DeviceBinding, P: ParallelMonoid, //, C: _ValueCodec](
    ctx: DeviceContext, job: Expression[TensorExpr[B]], request: Reduction[P],
    mut scratch: DeviceBuffer[C.Word], mut answer: DeviceBuffer[C.Word],
) raises:
    """Submit a typed reduction using the supplied native word representation."""
    _require_device(ctx)
    enqueue_reduce[P, C](ctx, job._binding, scratch, answer)


def enqueue[
    B: _DeviceBinding, P: ParallelMonoid, reverse: Bool, exclusive: Bool, //, C: _ValueCodec,
](
    ctx: DeviceContext, job: Expression[TensorExpr[B]], request: Prefix[P, reverse, exclusive],
    mut scratch: DeviceBuffer[C.Word], mut answer: DeviceBuffer[C.Word],
    mut output: DeviceBuffer[C.Word],
) raises:
    """Submit ordered prefixes with a full reduction per row."""
    _require_device(ctx)
    var shape = Batch(request.rows, _width(len(job), request.rows))
    enqueue_prefix[P, C, reverse, exclusive](ctx, job._binding, shape, scratch, answer, output)


def enqueue[
    B: _DeviceBinding, S: _DeviceBinding, //, C: _ValueCodec, Y: _ValueCodec,
    step: def(var C.Value, var B.View.Element) thin -> Tuple[C.Value, Y.Value],
    reverse: Bool,
](
    ctx: DeviceContext, job: Expression[TensorExpr[B]],
    request: Scan[C.Value, B.View.Element, Y.Value, step, reverse],
    seeds: Expression[TensorExpr[S]], final: _Rows[C.Word, _], output: _Rows[Y.Word, _],
) raises:
    """Submit an independent ordered recurrence per row."""
    _require_device(ctx)
    var shape = Batch(request.rows, _width(len(job), request.rows))
    enqueue_scan[C, Y, step, reverse](ctx, job._binding, seeds._binding, shape, final, output)
