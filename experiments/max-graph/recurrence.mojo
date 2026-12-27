"""Two bounded states and a scalar emission at each input position."""

from layout import ImmTileTensor, TensorLayout
from layout.tensor_engine import TensorEngine
from max.gpu.host import DeviceContext
from std.sys.info import size_of
from _fp_gpu._batch import _ProductBinding
from _fp_gpu._binding import _TensorBinding
from _fp_gpu._scan import _Dense, _enqueue_scan
from _fp_gpu._value_codec import _ProductWords, _ScalarWords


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
    comptime Inputs = _TensorBinding[dtype, I, i, A]
    comptime Seeds = _ProductBinding[_TensorBinding[dtype, L, l, B], _TensorBinding[dtype, R, r, D]]
    comptime Item = _ScalarWords[dtype]
    comptime Carry = _ProductWords[Item, Item]
    var seeds = Seeds.Args(left.copy(), right.copy())
    _enqueue_scan[Inputs, Seeds, Carry, Item, advance[dtype], reverse](
        ctx, source, seeds, final, output, width, batches,
    )
