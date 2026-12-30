"""Two bounded states and a scalar emission at each input position."""

from layout import ImmTileTensor, TensorLayout
from layout.tensor_engine import TensorEngine
from max.gpu.host import DeviceContext
from nn.slice import slice_dim_as_view
from fp.iteration._sources import _check_slice
from std.sys.info import size_of
from fp_gpu import Batch, ProductWords, ScalarWords, enqueue_scan, resident
from _fp_gpu._rows import _Rows as _Dense


comptime State[dtype: DType] = Tuple[Scalar[dtype], Scalar[dtype]]


def advance[dtype: DType](
    var state: State[dtype], var item: Scalar[dtype],
) -> Tuple[State[dtype], Scalar[dtype]]:
    # The inputs and seeds may span the native range. After taking the
    # remainder, even signed 16-bit intermediates stay in [-4500, 4500].
    var a = (state[0] % 251 + item % 251) % 251
    var b = ((state[1] % 251) * 17 + a) % 251
    return ((a, b), b)


def enqueue[
    reverse: Bool, dtype: DType, I: TensorLayout, L: TensorLayout, R: TensorLayout,
    i: ImmOrigin, l: ImmOrigin, r: ImmOrigin, A: TensorEngine, B: TensorEngine, D: TensorEngine,
](
    ctx: DeviceContext, source: ImmTileTensor[dtype, I, i, Engine=A],
    left: ImmTileTensor[dtype, L, l, Engine=B], right: ImmTileTensor[dtype, R, r, Engine=D],
    final: _Dense[dtype, _], output: _Dense[dtype, _], width: Int, batches: Int,
) raises:
    comptime assert dtype.is_integral() and dtype.is_signed() and size_of[Scalar[dtype]]() >= 2
    var batch = Batch(batches, width)
    # MAX clamps slice bounds. Reject short inputs before binding physical views.
    var count = width * batches
    _check_slice(Int(source.dim[0]()), 0, count, 1)
    _check_slice(Int(left.dim[0]()), 0, batches, 1)
    _check_slice(Int(right.dim[0]()), 0, batches, 1)
    var items = resident(slice_dim_as_view[dtype, 0](source, 0, count, 1))
    var seeds = resident(slice_dim_as_view[dtype, 0](left, 0, batches, 1)).pair(
        resident(slice_dim_as_view[dtype, 0](right, 0, batches, 1))
    )
    comptime Item = ScalarWords[dtype]
    comptime Carry = ProductWords[Item, Item]
    enqueue_scan[Carry, Item, advance[dtype], reverse](ctx, items, seeds, batch, final, output)
