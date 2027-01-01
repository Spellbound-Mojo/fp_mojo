"""Explicit algebraic permissions and storage for native tensor submissions."""

from max.gpu.host import DeviceBuffer, DeviceContext
from fp.algebra._parallel import ParallelMonoid
from _fp_gpu._binding import _DeviceBinding
from _fp_gpu._value_codec import _ValueCodec
from _fp_gpu._rows import _row_requirements
from _fp_gpu._reduction import _Encoded
from _fp_gpu._indexed_reduction import _enqueue_reduction, _reduction_schedule
from _fp_gpu._prefix import _PrefixSchedule, _enqueue_prefix
from _fp_gpu._scan import _enqueue_scan
from _fp_gpu._rows import _Rows as _Dense
from ._expression import TensorExpr
from .batching import Batch


def _scratch[C: _ValueCodec](rows: Int, batches: Int) raises -> Int:
    var required = _row_requirements[C.Size](rows * batches, batches)
    if not required:
        raise Error("unrepresentable parallel storage requirements")
    return required.value().scratch


def reduction_scratch[C: _ValueCodec](length: Int) raises -> Int:
    """Return required scratch in words for one nonempty reduction.

    Parameters:
        C: Codec that determines the number and type of words per value.

    Args:
        length: Number of input positions, greater than zero.

    Returns:
        The required number of scratch words, measured in elements of the codec’s word type.

    Raises:
        Error: The input length or encoded storage exceeds the supported range.
    """
    return _scratch[C](_reduction_schedule(length).rows, 1)


def prefix_scratch[C: _ValueCodec](batch: Batch) raises -> Int:
    """Return required scratch in words for all sequences together.

    Parameters:
        C: Codec that determines the number and type of words per value.

    Args:
        batch: Number of sequences and positions per sequence.

    Returns:
        The number of scratch words for all sequences.

    Raises:
        Error: The encoded workspace size cannot be represented.
    """
    return _scratch[C](_PrefixSchedule(batch._width).rows, batch._batches)


def enqueue_reduce[
    B: _DeviceBinding, //, P: ParallelMonoid, C: _ValueCodec,
](
    ctx: DeviceContext, source: TensorExpr[B],
    mut scratch: DeviceBuffer[C.Word], mut answer: DeviceBuffer[C.Word],
) raises:
    """Reduce in source order. P must admit every adjacent regrouping.

    Parameters:
        B: Binding for the resident input expression.
        P: Associative operation with an identity that permits regrouping adjacent values.
        C: Codec that determines the number and type of words per value.

    Args:
        ctx: MAX context for the stream that owns all operands.
        source: Resident input expression, kept alive until completion.
        scratch: Disjoint workspace sized in codec words.
        answer: Storage for the encoded reduction of the entire input.

    Raises:
        Error: The device, dimensions or storage are incompatible, or MAX cannot queue the work.
    """
    _enqueue_reduction[_Encoded[P, C], B](ctx, source._args, scratch, answer, len(source))


def enqueue_prefix[
    B: _DeviceBinding, //, P: ParallelMonoid, C: _ValueCodec,
    reverse: Bool = False, exclusive: Bool = False,
](
    ctx: DeviceContext, source: TensorExpr[B], batch: Batch,
    mut scratch: DeviceBuffer[C.Word], mut answer: DeviceBuffer[C.Word],
    mut output: DeviceBuffer[C.Word],
) raises:
    """Queue independent prefixes and the full reduction of each sequence.

    Parameters:
        B: Binding for the resident input expression.
        P: Associative operation with an identity that permits regrouping adjacent values.
        C: Codec that determines the number and type of words per value.
        reverse: Traverse each row from the last position to the first.
        exclusive: Emit the running total before including the current item.

    Args:
        ctx: MAX context for the stream that owns all operands.
        source: Resident input expression, kept alive until completion.
        batch: Number of sequences and positions per sequence.
        scratch: Disjoint workspace sized in codec words.
        answer: One encoded total per sequence.
        output: One encoded prefix per input position.

    Raises:
        Error: The device, dimensions or storage are incompatible, or MAX cannot queue the work.
    """
    batch._check_items(len(source))
    _enqueue_prefix[_Encoded[P, C], B, reverse, exclusive](
        ctx, source._args, scratch, answer, output, batch._width, batch._batches,
    )


def enqueue_scan[
    B: _DeviceBinding, S: _DeviceBinding, //, C: _ValueCodec, Y: _ValueCodec,
    step: def(var C.Value, var B.View.Element) thin -> Tuple[C.Value, Y.Value],
    reverse: Bool = False,
](
    ctx: DeviceContext, source: TensorExpr[B], seeds: TensorExpr[S], batch: Batch,
    final: _Dense[C.Word, _], output: _Dense[Y.Word, _],
) raises:
    """Run a sequential recurrence per sequence, without regrouping its steps.

    Supply one initial carry per sequence. The final and emitted rows use
    separate encodings. Reverse traversal keeps emissions at input positions.
    Keep all input and output owners disjoint and live through completion.

    Parameters:
        B: Binding for the resident input expression.
        S: Binding for the initial carries.
        C: Codec for the carry.
        Y: Codec for each emitted value.
        step: Function returning the next carry and one output.
        reverse: Process the last position first without reversing output storage.

    Args:
        ctx: MAX context for the stream that owns all operands.
        source: Resident input expression, kept alive until completion.
        seeds: One initial carry per sequence.
        batch: Number of sequences and positions per sequence.
        final: Destination for the final carry of each sequence.
        output: Destination for the value emitted at each input position.

    Raises:
        Error: The device, dimensions or storage are incompatible, or MAX cannot queue the work.
    """
    batch._check_items(len(source))
    if len(seeds) != batch._batches:
        raise Error("scan requires one seed per sequence")
    _enqueue_scan[B, S, C, Y, step, reverse](
        ctx, source._args, seeds._args, final, output, batch._width, batch._batches,
    )
