"""Write independently readable positions to a supplied device tensor."""

from layout import MutTileTensor, TensorLayout
from layout.tensor_engine import DefaultEngine, TensorEngine
from max.algorithm import elementwise
from max.gpu import global_idx
from max.gpu.host import DeviceBuffer, DeviceContext
from std.builtin.rebind import downcast, rebind_var
from std.math import ceildiv
from std.utils.coord import Coord
from ._binding import _DeviceBinding, _PhysicalTensor, _ValueCapture, _require_extent
from ._rows import _write_row
from ._value_codec import _ValueCodec, _ScalarWords


@inline(.always)
def _write_position[B: _DeviceBinding, step: Int, C: _ValueCodec, dtype: DType,
                    L: TensorLayout, E: TensorEngine](
    inputs: B.DeviceArgs, output: MutTileTensor[dtype, L, _, Engine=E], count: Int32, i: Int,
):
    comptime assert B.View.Element == C.Value and dtype == C.Word
    var view = B.bind(inputs, count)
    var words = C.encode(rebind_var[C.Value](view._read(i)))
    _write_row(rebind[Array[Scalar[dtype], C.Size]](words), output, i, step)


def _store[B: _DeviceBinding, dtype: DType, L: TensorLayout, E: TensorEngine, step: Int, C: _ValueCodec](
    inputs: B.DeviceArgs, output: MutTileTensor[dtype, L, MutAnyOrigin, Engine=E], count: Int32,
):
    var i = global_idx.x
    if i < Int(count):
        _write_position[B, step, C](inputs, output, count, i)


def _enqueue_values[B: _DeviceBinding, step: Int, C: _ValueCodec,
                    A: ImplicitlyCopyable & RegisterPassable & Deinitable,
                    dtype: DType, L: TensorLayout, E: TensorEngine](
    ctx: DeviceContext, inputs: A, output: MutTileTensor[dtype, L, _, Engine=E], count: Int32,
) raises:
    # A named native type parameter lets Mojo capture a composite value.
    comptime assert A == B.DeviceArgs

    def write[width: Int, alignment: Int = 1](idx: Coord) {var}:
        _write_position[B, step, C](rebind[B.DeviceArgs](inputs), output, count, Int(idx[0]))

    elementwise[1](write, Coord(Int(count)), ctx)


def _enqueue_into[B: _DeviceBinding, dtype: DType, L: TensorLayout, E: TensorEngine,
                  step: Int = 1, C: _ValueCodec = _ScalarWords[dtype]](
    ctx: DeviceContext, inputs: B.Args, output: MutTileTensor[dtype, L, _, Engine=E], n: Int,
) raises:
    """Enqueue one writer per position on the caller's stream.

    The caller provides a disjoint writable tensor with distinct positions
    and keeps all storage live through completion. No workspace is required.
    """
    comptime assert B.View.Element == C.Value and dtype == C.Word and C.Size > 0
    comptime assert output.flat_rank == 1
    comptime assert step > 0, "output positions must have a positive stride"
    # Count writable positions before multiplying any index by its step.
    _require_extent(n, min(ceildiv(Int(output.dim[0]()), step) // C.Size, Int(Int32.max)))
    B.validate(inputs, n)
    if not n:
        return
    comptime if _ValueCapture[B] and E == DefaultEngine[element_width=1]:
        comptime assert B.Args == B.DeviceArgs
        comptime if conforms_to(B, _PhysicalTensor) and step == 1 and C == _ScalarWords[dtype]:
            comptime T = downcast[B, _PhysicalTensor]
            comptime assert T.D == dtype
            ref src = rebind[T.Args](inputs)
            if T.contiguous(src) and Int(output.dynamic_stride(0)) == 1:
                # Copy only the initialized prefix, even for staged expressions.
                var source = T.buffer(ctx, src)
                var destination = output.to_device_buffer(ctx)
                var active = destination.create_sub_buffer[dtype](0, n)
                var source_prefix = rebind[DeviceBuffer[dtype]](source).create_sub_buffer[dtype](0, n)
                ctx.enqueue_copy(active, source_prefix)
                return

        comptime Capture = downcast[B.Args, ImplicitlyCopyable & RegisterPassable & Deinitable]
        _enqueue_values[B, step, C](ctx, rebind[Capture](inputs), output, Int32(n))
    else:
        # A borrowed operand or an engine requiring conversion needs
        # MAX's encoded launch ABI. Both routes share the position writer.
        comptime threads = 128
        ctx.enqueue_function[_store[B, dtype, L, E, step, C]](
            inputs, output, Int32(n), grid_dim=ceildiv(n, threads), block_dim=threads,
        )
