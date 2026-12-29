"""Apply MAX rowwise reductions to the caller's validated level layout."""

from algorithm import rowwise
from algorithm.reduce_op import ReduceOp, Reducer
from layout import TileTensor, row_major
from max.gpu import WARP_SIZE
from max.gpu.host import DeviceBuffer, DeviceContext
from std.builtin.rebind import rebind_var
from std.sys.info import size_of
from std.utils.coord import Coord
from fp._internal.levels import Level
from ._binding import _DeviceBinding, _TensorBinding
from ._reduction import _ExactSum, _PermutableAddition, _ReductionCodec
from ._rows import _Rows


struct _RowSum[C: _ReductionCodec](ReduceOp):
    """Expose the admitted scalar algebra through MAX's ReduceOp interface."""

    comptime Single = Self
    comptime width = 1
    # Naming the concrete witness preserves the non-raising native signature.
    comptime Sum = _ExactSum[Self.C.Word].Algebra
    var value: Scalar[Self.C.Word]

    def __init__(out self):
        comptime assert _PermutableAddition[Self.C]
        self.value = Self.Sum.empty()

    def accumulate[val_dtype: DType, w: Int](
        mut self, val: SIMD[val_dtype, w], idx: SIMD[.int64, w] = SIMD[.int64, w](0),
    ):
        comptime assert w == Self.width
        self.value = Self.Sum.combine(self.value, val[0].cast[Self.C.Word]())

    def join(mut self, other: Self):
        self.accumulate[Self.C.Word, 1](other.value)

    def __getitem__(self, j: Int) -> Self.Single:
        return self

    def __setitem__(mut self, j: Int, s: Self.Single):
        self.value = s.value

    def join_parallel[R: Reducer](mut self, reducer: R):
        # MAX's scalar sum supports 32- and 64-bit integers. Its generic
        # reducer uses the same associative join for other word sizes.
        comptime if size_of[Scalar[Self.C.Word]]() in (4, 8):
            self.value = reducer.sum(self.value)
        else:
            reducer.generic(self)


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
        var state = _RowSum[C]()

        def tile[ws: Int](mut accum: _RowSum[C], index: type_of(coords)) {var}:
            comptime assert ws == 1
            var i = Int(index[0]) * WARP_SIZE + Int(index[1])
            if i < n:
                var view = B.bind(rebind[B.DeviceArgs](args), Int32(n))
                accum.accumulate[C.Word, 1](rebind_var[Scalar[C.Word]](view._read(i)))

        rowwise.reduce(coords, WARP_SIZE, context, state, tile)
        rowwise.pjoin(state, context)

        def emit() {var}:
            result[Int(coords[0])] = state.value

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
