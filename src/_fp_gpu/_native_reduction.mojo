"""MAX row reductions over the validated caller-owned scratch plan."""

from layout import TileTensor, row_major
from max.algorithm.backend.gpu.reduction import reduce_launch
from max.gpu import WARP_SIZE
from std.math import ceildiv
from max.gpu.host import DeviceBuffer, DeviceContext
from std.utils.coord import Coord
from std.utils.static_tuple import StaticTuple
from std.builtin.rebind import rebind_var
from ._binding import _DeviceBinding
from ._reduction import _ReductionCodec, _PermutableAddition


def _enqueue_native_sum[
    C: _ReductionCodec, B: _DeviceBinding,
    A: ImplicitlyCopyable & RegisterPassable & Deinitable,
](
    ctx: DeviceContext, args: A, scratch: DeviceBuffer[C.Word], answer: DeviceBuffer[C.Word],
    n: Int, source: Int, target: Int,
) raises:
    comptime assert _PermutableAddition[C] and A == B.DeviceArgs
    var groups = ceildiv(n, WARP_SIZE)
    # The validated level layout keeps these regions disjoint. Separate
    # native descriptors preserve their origins across MAX's two closures.
    var input_storage = scratch.create_sub_buffer[C.Word](max(source, 0), n if source >= 0 else 1)
    var output_storage = (
        answer.create_sub_buffer[C.Word](0, 1) if groups == 1
        else scratch.create_sub_buffer[C.Word](target, groups)
    )
    var partials = TileTensor(input_storage, row_major(len(input_storage))).as_imm()
    var result = TileTensor(output_storage, row_major(len(output_storage)))

    def read[dtype: DType, width: Int](index: Coord) {var} -> SIMD[dtype, width]:
        var values = SIMD[dtype, width](0)
        var view = B.bind(rebind[B.DeviceArgs](args), Int32(n))
        comptime for k in range(width):
            var i = Int(index[0]) * WARP_SIZE + Int(index[1]) + k
            if i < n:
                if source < 0:
                    var value = rebind_var[Scalar[C.Word]](view._read(i))
                    values[k] = value.cast[dtype]()
                else:
                    values[k] = partials[i].cast[dtype]()
        return values

    def write[dtype: DType, width: SIMDLength](
        index: Coord, values: StaticTuple[SIMD[dtype, width], 1],
    ) {var}:
        comptime for k in range(width):
            var row = Int(index[0]) + k
            if row < groups:
                result[row] = values[0][k].cast[C.Word]()

    def add[ty: DType, width: SIMDLength, reduction_idx: Int](
        left: SIMD[ty, width], right: SIMD[ty, width],
    ) -> SIMD[ty, width]:
        return left + right

    # The validated plan supplies the rows and their storage. Each native
    # row has WARP_SIZE positions, below MAX 26.8's threshold for allocating
    # additional partials. MAX selects the physical launch geometry.
    reduce_launch[reduce_dim=1](
        Coord(groups, min(n, WARP_SIZE)), StaticTuple[Scalar[C.Word], 1](0), read, write, add, ctx
    )
