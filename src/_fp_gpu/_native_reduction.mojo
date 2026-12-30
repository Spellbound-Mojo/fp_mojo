"""Apply MAX rowwise reductions to the caller's validated level layout."""

from algorithm import rowwise
from builtin_kernels.monoids import ReduceSum
from layout import TileTensor, row_major
from max.gpu import WARP_SIZE
from max.gpu.host import DeviceBuffer, DeviceContext
from std.builtin.rebind import rebind_var
from std.utils.coord import Coord
from fp._internal.levels import Level
from ._binding import _DeviceBinding, _TensorBinding
from ._reduction import _PermutableAddition, _ReductionCodec
from ._rows import _Rows


def _enqueue_value_rows[
    C: _ReductionCodec, B: _DeviceBinding,
    A: ImplicitlyCopyable & RegisterPassable & Deinitable, o: MutOrigin,
](ctx: DeviceContext, args: A, result: _Rows[C.Word, o], n: Int) raises:
    comptime assert _PermutableAddition[C] and A == B.DeviceArgs
    comptime assert B.View.Element == C.Execution.Algebra.Value

    def body[params: rowwise.ContextParams](
        row: Coord, mut context: rowwise.Context[params],
    ) {var}:
        var coords = row.make_dynamic[DType.int]()
        var state = ReduceSum[C.Word, 1]()

        def tile[ws: Int](mut accum: ReduceSum[C.Word, 1], index: type_of(coords)) {var}:
            comptime assert ws == 1
            var i = Int(index[0]) * WARP_SIZE + Int(index[1])
            if i < n:
                var view = B.bind(rebind[B.DeviceArgs](args), Int32(n))
                accum.accumulate[C.Word, 1](rebind_var[Scalar[C.Word]](view._read(i)))

        rowwise.reduce(coords, WARP_SIZE, context, state, tile)
        rowwise.pjoin(state, context)

        def emit() {var}:
            result[Int(coords[0])] = state.acc[0]

        rowwise.once(emit, context)

    # One scalar per logical position. MAX chooses how many rows to run
    # together and which participants cooperate on each row.
    rowwise.launch[axis=1, simd_width=1, num_phases=1, max_simd_width=1](
        body, Coord(Int(result.dim[0]()), WARP_SIZE), ctx
    )


def _enqueue_native_sum[
    C: _ReductionCodec, B: _DeviceBinding,
    A: ImplicitlyCopyable & RegisterPassable & Deinitable,
](
    ctx: DeviceContext, args: A, scratch: DeviceBuffer[C.Word], answer: DeviceBuffer[C.Word],
    level: Level,
) raises:
    # The level layout supplies disjoint input and output regions. Bounded
    # native descriptors preserve their origins and exclude unused capacity.
    var output_storage = (
        answer.create_sub_buffer[C.Word](0, 1) if level.groups == 1
        else scratch.create_sub_buffer[C.Word](level.target, level.groups)
    )
    var result = TileTensor(output_storage, row_major(len(output_storage)))
    _enqueue_value_rows[C, B](ctx, args, result, level.count)


def _enqueue_stored_sum[C: _ReductionCodec](
    ctx: DeviceContext, scratch: DeviceBuffer[C.Word], answer: DeviceBuffer[C.Word],
    level: Level,
) raises:
    # Stored levels have their own direct native binding, even when the
    # original positions required a custom operand encoder.
    var input_storage = scratch.create_sub_buffer[C.Word](level.source, level.count)
    var layout = row_major(level.count)
    var values = TileTensor(input_storage, layout).as_imm()
    comptime Stored = _TensorBinding[C.Word, type_of(layout), type_of(values).origin]
    _enqueue_native_sum[C, Stored](ctx, values, scratch, answer, level)
