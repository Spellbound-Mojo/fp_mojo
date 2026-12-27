"""Write independently readable positions to a supplied device tensor."""

from layout import MutTileTensor, TensorLayout
from layout.tensor_engine import TensorEngine
from max.gpu import global_idx
from max.gpu.host import DeviceContext
from std.builtin.rebind import rebind_var
from std.math import ceildiv
from ._binding import _DeviceBinding, _require_extent


def _store[B: _DeviceBinding, dtype: DType, L: TensorLayout, E: TensorEngine, step: Int](
    inputs: B.DeviceArgs, output: MutTileTensor[dtype, L, MutAnyOrigin, Engine=E], count: Int32,
):
    comptime assert B.View.Element == Scalar[dtype]
    comptime assert output.flat_rank == 1
    var i = global_idx.x
    if i < Int(count):
        var view = B.bind(inputs, count)
        output[i * step] = rebind_var[Scalar[dtype]](view._read(i))


def _enqueue_into[B: _DeviceBinding, dtype: DType, L: TensorLayout, E: TensorEngine, step: Int = 1](
    ctx: DeviceContext, inputs: B.Args, output: MutTileTensor[dtype, L, _, Engine=E], n: Int,
) raises:
    """Enqueue one writer per position on the caller's stream.

    The caller provides a disjoint writable tensor with distinct positions
    and keeps all storage live through completion. No workspace is required.
    """
    comptime assert B.View.Element == Scalar[dtype]
    comptime assert output.flat_rank == 1
    comptime assert step > 0, "output positions must have a positive stride"
    # Count writable positions before multiplying any index by its step.
    _require_extent(n, min(ceildiv(Int(output.dim[0]()), step), Int(Int32.max)))
    B.validate(inputs, n)
    if n:
        comptime threads = 128
        ctx.enqueue_function[_store[B, dtype, L, E, step]](
            inputs, output, Int32(n), grid_dim=ceildiv(n, threads), block_dim=threads,
        )
