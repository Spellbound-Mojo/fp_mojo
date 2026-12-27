"""One launch for the native MAX client and the Graph extension."""

from layout import ImmTileTensor, MutTileTensor, TensorLayout
from layout.tensor_engine import TensorEngine
from max.gpu.host import DeviceContext
from fp.iteration._lane_views import _AtWidth
from fp_gpu import tensor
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
    var projected = tensor(values).map[
        Scalar[dtype], _AtWidth[Guarded[dtype], 1], stage[dtype]
    ](numerator)
    projected.enqueue_into(ctx, output)
