"""Ordered associative prefixes over independent, equal-length batches."""

from max.algorithm import elementwise
from std.utils.coord import Coord
from max.gpu import global_idx, block_idx, thread_idx, grid_dim, WARP_SIZE
from max.gpu.host import DeviceBuffer, DeviceContext
from max.gpu.primitives import warp
from layout import TileTensor, row_major
from std.builtin.rebind import downcast, rebind_var
from std.math import ceildiv
from fp._internal.errors import _propagate_error
from fp.algebra._parallel import _check_parallel
from ._schedule import WarpPlan
from ._binding import _DeviceBinding, _ValueCapture
from fp.arrays._terminals import _position
from ._rows import _Rows, _read_row, _write_row, _row_storage_fits, _batch_fits
from ._reduction import _ReductionCodec, _ScalarAddition, _combine_words


comptime _PrefixSchedule = WarpPlan[True]


trait _PrefixOutput:
    """Write one finalized prefix without changing its computation."""
    comptime Source: _DeviceBinding
    comptime Arguments: AnyType
    comptime Codec: _ReductionCodec
    comptime Written: DType

    @staticmethod
    def write[o: MutOrigin](
        args: Self.Arguments, output: _Rows[Self.Written, o],
        n: Int32, index: Int, words: Self.Codec.Words,
    ):
        ...


struct _PrefixRows[B: _DeviceBinding, C: _ReductionCodec](_PrefixOutput):
    comptime Source = Self.B
    comptime Arguments = type_of(None)
    comptime Codec = Self.C
    comptime Written = Self.C.Word

    @staticmethod
    def write[o: MutOrigin](
        args: Self.Arguments, output: _Rows[Self.Written, o],
        n: Int32, index: Int, words: Self.Codec.Words,
    ):
        _write_row(words, output, index)


@inline(.always)
def _join[C: _ReductionCodec, reverse: Bool](
    earlier: C.Words, later: C.Words,
) raises C.Execution.Algebra.Error -> C.Words:
    # Traversal runs backwards for suffixes but operands remain in input order.
    comptime if reverse:
        return _combine_words[C](later, earlier)
    else:
        return _combine_words[C](earlier, later)


@inline(.always)
def _inclusive[C: _ReductionCodec, reverse: Bool](
    var words: C.Words,
) raises C.Execution.Algebra.Error -> C.Words:
    comptime assert WARP_SIZE == 32
    comptime if _ScalarAddition[C]:
        # Lanes already follow traversal order. Keep inclusive summaries
        # here even for exclusive output and for guarded rank scatter.
        words[0] = warp.prefix_sum(words[0])
    else:
        for level in range(5):
            var distance = 1 << level
            var earlier = words.copy()
            comptime for k in range(C.Size):
                earlier[k] = warp.shuffle_up(words[k], UInt32(distance))
            if thread_idx.x >= distance:
                words = _join[C, reverse](earlier, words)
    return words^


def _local_prefixes[C: _ReductionCodec, B: _DeviceBinding, reverse: Bool](
    args: B.DeviceArgs, scratch: _Rows[C.Word], answer: _Rows[C.Word],
    count: Int32, source: Int32, previous: Int32, target: Int32, rows: Int32,
):
    comptime assert B.View.Element == C.Execution.Algebra.Value
    _check_parallel[C.Execution]()
    var i = global_idx.x
    var base = block_idx.y * Int(rows)
    var words: C.Words
    try:
        words = C.encode(C.Execution.Algebra.empty())
        if i < Int(count):
            if source < 0:
                var view = B.bind(args, Int32(grid_dim.y * Int(count)))
                var at = block_idx.y * Int(count) + _position[reverse](i, Int(count))
                words = C.encode(rebind_var[C.Execution.Algebra.Value](view._read(at)))
            else:
                var end = min((i + 1) * WARP_SIZE, Int(previous))
                _read_row(words, scratch, base + Int(source) + end - 1)
        words = _inclusive[C, reverse](words^)
        if i < Int(count):
            _write_row(words, scratch, base + Int(target) + i)
        if grid_dim.x == 1 and thread_idx.x == WARP_SIZE - 1:
            _write_row(words, answer, block_idx.y)
    except e:
        comptime assert type_of(e) == Never
        _propagate_error[Never](e^)


@inline(.always)
def _distribution_words[C: _ReductionCodec, reverse: Bool, exclusive: Bool, o: MutOrigin](
    scratch: _Rows[C.Word, o], count: Int, start: Int, rows: Int, i: Int, batch: Int,
) raises C.Execution.Algebra.Error -> C.Words:
    var base = batch * rows + start
    var group = i // WARP_SIZE
    # Only the final output shifts. Every stored summary is inclusive.
    var shift = exclusive and start == 0
    var words = C.encode(C.Execution.Algebra.empty())
    if not shift or i % WARP_SIZE != 0:
        _read_row(words, scratch, base + i - Int(shift))
    if group > 0:
        var parent = words.copy()
        _read_row(parent, scratch, base + count + group - 1)
        words = _join[C, reverse](parent, words)
    return words^


@inline(.always)
def _distribute_position[
    P: _PrefixOutput, C: _ReductionCodec, reverse: Bool, exclusive: Bool,
    so: MutOrigin, oo: MutOrigin,
](
    args: P.Arguments, scratch: _Rows[C.Word, so], output: _Rows[P.Written, oo],
    count: Int, rows: Int, batches: Int, i: Int, batch: Int,
):
    comptime assert C == P.Codec
    try:
        var words = _distribution_words[C, reverse, exclusive](scratch, count, 0, rows, i, batch)
        var index = batch * count + _position[reverse](i, count)
        P.write(args, output, Int32(batches * count), index, rebind[P.Codec.Words](words))
    except e:
        comptime assert type_of(e) == Never
        _propagate_error[Never](e^)


def _distribute[P: _PrefixOutput, C: _ReductionCodec, reverse: Bool, exclusive: Bool](
    args: P.Arguments, scratch: _Rows[C.Word], output: _Rows[P.Written],
    count: Int32, rows: Int32,
):
    var i = global_idx.x
    if i < Int(count):
        _distribute_position[P, C, reverse, exclusive](
            args, scratch, output, Int(count), Int(rows), grid_dim.y, i, block_idx.y
        )


def _enqueue_propagation[C: _ReductionCodec, reverse: Bool](
    ctx: DeviceContext, scratch: DeviceBuffer[C.Word],
    count: Int, start: Int, rows: Int, batches: Int,
) raises:
    var storage = scratch.create_sub_buffer[C.Word](0, len(scratch))
    var partials = TileTensor(storage, row_major(len(storage)))

    def propagate[width: Int, alignment: Int = 1](index: Coord) {var}:
        var batch = Int(index[0])
        var i = Int(index[1])
        try:
            var words = _distribution_words[C, reverse, False](partials, count, start, rows, i, batch)
            _write_row(words, partials, batch * rows + start + i)
        except e:
            comptime assert type_of(e) == Never
            _propagate_error[Never](e^)

    elementwise[1](propagate, Coord(batches, count), ctx)


def _enqueue_distribution[
    P: _PrefixOutput, C: _ReductionCodec, reverse: Bool, exclusive: Bool,
    A: ImplicitlyCopyable & RegisterPassable & Deinitable,
](
    ctx: DeviceContext, args: A, scratch: DeviceBuffer[C.Word], output: DeviceBuffer[P.Written],
    count: Int, rows: Int, batches: Int,
) raises:
    comptime assert A == P.Arguments
    var storage = scratch.create_sub_buffer[C.Word](0, len(scratch))
    var target = output.create_sub_buffer[P.Written](0, len(output))
    var partials = TileTensor(storage, row_major(len(storage)))
    var result = TileTensor(target, row_major(len(target)))

    def distribute[width: Int, alignment: Int = 1](index: Coord) {var}:
        _distribute_position[P, C, reverse, exclusive](
            rebind[P.Arguments](args), partials, result,
            count, rows, batches, Int(index[1]), Int(index[0])
        )

    elementwise[1](distribute, Coord(batches, count), ctx)


def _fill_empty[C: _ReductionCodec](
    ctx: DeviceContext, answer: DeviceBuffer[C.Word], batches: Int,
) raises:
    var active = answer.create_sub_buffer[C.Word](0, batches * C.Size)
    var result = TileTensor(active, row_major(len(active)))

    def fill[width: Int, alignment: Int = 1](index: Coord) {var}:
        try:
            _write_row(C.encode(C.Execution.Algebra.empty()), result, Int(index[0]))
        except e:
            comptime assert type_of(e) == Never
            _propagate_error[Never](e^)

    elementwise[1](fill, Coord(batches), ctx)


def _enqueue_prefix_levels[P: _PrefixOutput, reverse: Bool, exclusive: Bool](
    ctx: DeviceContext, args: P.Source.Args, scratch: DeviceBuffer[P.Codec.Word],
    answer: DeviceBuffer[P.Codec.Word], output: DeviceBuffer[P.Written],
    plan: _PrefixSchedule, batches: Int,
) raises:
    """Queue validated batches. Storage and input owners stay live through completion."""
    comptime C = P.Codec
    _check_parallel[C.Execution]()
    if not len(plan):
        _fill_empty[C](ctx, answer, batches)
        return
    var result = TileTensor(answer, row_major(len(answer)))
    var partials = TileTensor(scratch, row_major(len(scratch)))
    var dst = TileTensor(output, row_major(len(output)))
    for i in range(len(plan)):
        ref level = plan.levels[i]
        ctx.enqueue_function[_local_prefixes[C, P.Source, reverse]](
            args, partials, result, Int32(level.count), Int32(level.source),
            Int32(level.previous), Int32(level.target), Int32(plan.rows),
            grid_dim=(level.groups, batches), block_dim=WARP_SIZE,
        )
    # The root already contains global prefixes. A one-warp leaf must
    # still write the output, even when it is also the root.
    for i in range(max(0, len(plan) - 2), -1, -1):
        ref level = plan.levels[i]
        if level.target > 0:
            _enqueue_propagation[C, reverse](ctx, scratch, level.count, level.target, plan.rows, batches)
        else:
            # A dense prefix is complete in scratch. Only a guarded
            # scatter needs the original source and its launch ABI.
            comptime if P.Arguments == type_of(None):
                _enqueue_distribution[P, C, reverse, exclusive](
                    ctx, None, scratch, output, level.count, plan.rows, batches
                )
            elif _ValueCapture[P.Source]:
                comptime A = downcast[P.Source.Args, ImplicitlyCopyable & RegisterPassable & Deinitable]
                _enqueue_distribution[P, C, reverse, exclusive](
                    ctx, rebind[A](args), scratch, output, level.count, plan.rows, batches
                )
            else:
                ctx.enqueue_function[_distribute[P, C, reverse, exclusive]](
                    args, partials, dst, Int32(level.count), Int32(plan.rows),
                    grid_dim=(ceildiv(level.count, 128), batches), block_dim=128,
                )


def _enqueue_prefix[C: _ReductionCodec, B: _DeviceBinding, reverse: Bool, exclusive: Bool](
    ctx: DeviceContext, args: B.Args, scratch: DeviceBuffer[C.Word],
    answer: DeviceBuffer[C.Word], output: DeviceBuffer[C.Word], n: Int, batches: Int = 1,
) raises:
    """Scan equal contiguous batches and store packed prefix rows at input positions.

    The caller establishes the algebra's domain and disjoint storage.
    The answer always contains the full reduction of each batch, including
    the identity for a batch with no positions.
    """
    # The second grid dimension indexes batches and the flat input must
    # still fit the native binding's count. Check before any multiplication.
    if not _batch_fits(n, batches):
        raise Error("invalid prefix dimensions")
    B.validate(args, n * batches)
    var plan = _PrefixSchedule(n)
    if not _row_storage_fits[C.Size](plan.rows * batches, len(scratch), len(answer), batches):
        raise Error("prefix needs more scratch or answer storage")
    if len(output) // C.Size < n * batches:
        raise Error("prefix needs space for every row")
    _enqueue_prefix_levels[_PrefixRows[B, C], reverse, exclusive](
        ctx, args, scratch, answer, output, plan, batches,
    )
