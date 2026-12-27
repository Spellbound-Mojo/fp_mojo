"""One launch for the native MAX client and the Graph extension."""

from layout import ImmTileTensor, MutTileTensor, TensorLayout
from layout.tensor_engine import TensorEngine
from max.gpu.host import DeviceContext
from std.memory import ImmPointer
from fp.iteration._lane_views import _AtWidth, _lane_one
from _fp_gpu._binding import _TensorBinding, _MappedBinding
from _fp_gpu._materialize import _enqueue_into
from guarded import Guarded, stage


def enqueue[
    dtype: DType, L: TensorLayout, O: TensorLayout, o: ImmOrigin,
    E: TensorEngine, D: TensorEngine,
](
    ctx: DeviceContext, values: ImmTileTensor[dtype, L, o, Engine=E],
    output: MutTileTensor[dtype, O, _, Engine=D], numerator: Scalar[dtype],
) raises:
    comptime assert values.flat_rank == 1 and output.flat_rank == 1
    var n = Int(values.dim[0]())
    if n != Int(output.dim[0]()):
        raise Error("guarded projection requires equal input and output extents")
    comptime Source = _TensorBinding[dtype, L, o, E]
    comptime T = Scalar[dtype]
    comptime F = Guarded[dtype]
    var tensor = values.copy()
    var parameter = numerator
    comptime Mapped = _MappedBinding[
        Source, T, _AtWidth[F, 1], T, stage[dtype], _lane_one[T, F],
        origin_of(tensor), origin_of(parameter),
    ]
    var args = Mapped.operands(ImmPointer(to=tensor), ImmPointer(to=parameter))
    _enqueue_into[Mapped](ctx, args, output, n)
