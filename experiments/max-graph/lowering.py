"""Standard MAX Graph operations and native FP Mojo callback controls."""

from functools import partial
import operator
from pathlib import Path

from max.dtype import DType
from max.graph import StaticDim, TensorType, ops


def extensions(kernel: Path):
    """Load the host library, native bindings, public submissions and kernels."""
    return [kernel.with_name(name + ".mojoc") for name in ("fp", "_fp_gpu", "fp_gpu")] + [kernel]


def _operand(value, source):
    if value.rank != 1:
        raise ValueError("expected a rank-one tensor")
    if value.dtype != source.dtype or value.device != source.device:
        raise ValueError("all operands must share dtype and placement")


def _extent(value, source):
    _operand(value, source)
    if not isinstance(value.shape[0], StaticDim):
        raise ValueError("expected static extents")
    return int(value.shape[0])


def _validate_guarded(source, numerator):
    _operand(source, source)
    # These signed integer widths support the guarded division client.
    if source.dtype not in (DType.int16, DType.int32):
        raise ValueError("unsupported guarded projection dtype")
    if not 0 < numerator < 1 << (15 if source.dtype == DType.int16 else 31):
        raise ValueError("numerator must be positive and representable")


def guarded(source, numerator):
    """Expose this particular total masked integer expression to MAX Graph."""
    _validate_guarded(source, numerator)
    # Graph select may evaluate both branches. Form a valid denominator
    # before division, even when the rejected input is zero or signed min.
    zero = ops.constant(0, source.dtype, source.device)
    one = ops.constant(1, source.dtype, source.device)
    amount = ops.constant(numerator, source.dtype, source.device)
    accepted = source > zero
    safe = ops.where(accepted, source, one)
    return ops.where(accepted, ops.floor_div(amount, safe), zero)


def guarded_callback(source, numerator, *, _output=None):
    """Keep a native callback control for the same guarded projection."""
    _validate_guarded(source, numerator)
    result = TensorType(source.dtype, source.shape, device=source.device)
    return ops.custom(
        name="fp_guarded", device=source.device, values=[source],
        out_types=[result if _output is None else _output],
        parameters={"numerator": numerator},
    )[0].tensor


def scan(source, first, second, *, reverse=False, _final=None):
    """Infer a uniform batch from two seed columns and a flattened source."""
    count = _extent(source, source)
    batches = _extent(first, source)
    if _extent(second, source) != batches:
        raise ValueError("seed columns must have equal lengths")
    if not 1 <= batches <= 65535 or count > 1 << 30 or count % batches:
        raise ValueError("invalid rectangular scan dimensions")
    if source.dtype not in (DType.int16, DType.int32, DType.int64):
        raise ValueError("scan requires a signed integer of at least 16 bits")
    final = TensorType(source.dtype, [2 * batches], device=source.device)
    output = TensorType(source.dtype, [count], device=source.device)
    results = ops.custom(
        name="fp_scan", device=source.device, values=[source, first, second],
        out_types=[final if _final is None else _final, output],
        parameters={"width": count // batches, "batches": batches, "reverse": reverse},
    )
    return results[0].tensor, results[1].tensor


def window(source, start, stop, step=1):
    """Use FP's checked half-open slice contract before MAX indexing."""
    length = _extent(source, source)
    if step <= 0 or not 0 <= start <= stop <= length:
        raise ValueError("invalid indexed slice")
    return source[start:stop:step]


def paired(left, right):
    """Truncate a binary operation to the shorter domain before broadcasting."""
    a, b = _extent(left, left), _extent(right, left)
    return (left[:b] if a > b else left, right[:a] if b > a else right)


def guarded_differences(left, right, offset, numerator, *, start, stop, step=1):
    """Lower a sliced, shifted zip with a guarded quotient and an exact sum.

    All three inputs are signed 16-bit vectors, with one offset broadcast
    across the aligned positions. Widen before arithmetic. The sum must fit
    the signed 32-bit result even if every accepted divisor is one.
    """
    selected = window(left, start, stop, step)
    xs, ys = paired(selected, right)
    if left.dtype != DType.int16 or _extent(offset, left) != 1:
        raise ValueError("expected int16 vectors and one offset")
    count = _extent(xs, xs)
    if count == 0 or numerator * count >= 1 << 31:
        raise ValueError("expected a nonempty domain with a representable sum")
    bias = ops.broadcast_to(ops.cast(offset, DType.int32), xs.shape)
    differences = ops.cast(xs, DType.int32) + bias - ops.cast(ys, DType.int32)
    quotients = guarded(differences, numerator)
    return quotients, ops.sum(quotients)


def input_at(i):
    return lambda slots: slots[i]


def restricted(parent, start, stop, step):
    return lambda slots: window(parent(slots), start, stop, step)


def widened(parent):
    return lambda slots: ops.cast(parent(slots), DType.int32)


def broadcast(function, parent, value):
    def apply(slots):
        x = parent(slots)
        return function(x, ops.constant(value, x.dtype, x.device))
    return apply


def combined(function, left, right):
    return lambda slots: function(*paired(left(slots), right(slots)))


add_pair = partial(combined, operator.add)
subtract_pair = partial(combined, operator.sub)
multiply_pair = partial(combined, operator.mul)
add_value = partial(broadcast, operator.add)
subtract_value = partial(broadcast, operator.sub)
multiply_value = partial(broadcast, operator.mul)


def squared(parent):
    def apply(slots):
        x = parent(slots)
        return x * x
    return apply


def magnitude(parent):
    return lambda slots: ops.abs(parent(slots))


def projected(parent, numerator):
    return lambda slots: guarded(parent(slots), numerator)


def compile_plan(length, other, expression, total, *, cpu):
    """Emit the recognized expression once inside the MAX graph scope."""
    import numpy as np
    from max.driver import Accelerator, Buffer, CPU
    from max.engine import InferenceSession
    from max.graph import DeviceRef, Graph

    device = CPU() if cpu else Accelerator()
    target = DeviceRef.from_device(device)
    inputs = [TensorType(DType.int16, [n], device=target) for n in (length, other)]
    with Graph("fp_array_job", input_types=inputs) as graph:
        result = expression([v.tensor for v in graph.inputs])
        if total:
            graph.output(result, ops.sum(result))
        else:
            graph.output(result)
    ir = str(graph)
    assert "custom" not in ir and "transfer" not in ir
    if "rmo.div" in ir:
        assert ir.index("rmo.select") < ir.index("rmo.div")
    session = InferenceSession(devices=[device])
    model = session.load(graph)

    def execute(xs, ys):
        if len(xs) != length or len(ys) != other:
            raise ValueError("input lengths differ from the bound slots")
        arrays = [Buffer.from_numpy(np.array(x, dtype=np.int16)).to(device) for x in (xs, ys)]
        outputs = model.execute(*arrays)
        assert all(v.device == device for v in outputs)
        values = outputs[0].to(CPU()).to_numpy().tolist()
        if total:
            return values, outputs[1].to(CPU()).to_numpy().item()
        return values

    return execute
