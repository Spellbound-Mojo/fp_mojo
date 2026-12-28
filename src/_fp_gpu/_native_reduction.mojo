"""MAX row reductions over the validated caller-owned scratch plan."""

from layout import TileTensor, row_major
from max.algorithm.backend.gpu.reduction import reduce_launch
from max.gpu import WARP_SIZE
from std.math import ceildiv
from max.gpu.host import DeviceBuffer, DeviceContext
from std.utils.coord import Coord
from std.utils.static_tuple import StaticTuple
from std.builtin.rebind import rebind_var
from ._binding import _DeviceBinding, _TensorBinding
from ._rows import _Rows
from ._reduction import _ReductionCodec, _PermutableAddition


def _enqueue_value_rows[
    C: _ReductionCodec, B: _DeviceBinding,
    A: ImplicitlyCopyable & RegisterPassable & Deinitable, o: MutOrigin,
](ctx: DeviceContext, args: A, result: _Rows[C.Word, o], n: Int) raises:
    comptime assert _PermutableAddition[C] and A == B.DeviceArgs
    var groups = ceildiv(n, WARP_SIZE)

    def read[dtype: DType, width: Int](index: Coord) {var} -> SIMD[dtype, width]:
        var values = SIMD[dtype, width](0)
        var view = B.bind(rebind[B.DeviceArgs](args), Int32(n))
        comptime for k in range(width):
            var i = Int(index[0]) * WARP_SIZE + Int(index[1]) + k
            if i < n:
                var value = rebind_var[Scalar[C.Word]](view._read(i))
                values[k] = value.cast[dtype]()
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


def _enqueue_native_sum[
    C: _ReductionCodec, B: _DeviceBinding,
    A: ImplicitlyCopyable & RegisterPassable & Deinitable,
](
    ctx: DeviceContext, args: A, scratch: DeviceBuffer[C.Word], answer: DeviceBuffer[C.Word],
    n: Int, source: Int, target: Int,
) raises:
    var groups = ceildiv(n, WARP_SIZE)
    # The validated level layout keeps these regions disjoint. Native
    # descriptors retain their origins across MAX's input and output closures.
    var output_storage = (
        answer.create_sub_buffer[C.Word](0, 1) if groups == 1
        else scratch.create_sub_buffer[C.Word](target, groups)
    )
    var result = TileTensor(output_storage, row_major(len(output_storage)))
    if source < 0:
        _enqueue_value_rows[C, B](ctx, args, result, n)
    else:
        var input_storage = scratch.create_sub_buffer[C.Word](source, n)
        var values = TileTensor(input_storage, row_major(n)).as_imm()
        comptime Stored = _TensorBinding[C.Word, type_of(row_major(n)), type_of(values).origin]
        _enqueue_value_rows[C, Stored](ctx, values, result, n)
