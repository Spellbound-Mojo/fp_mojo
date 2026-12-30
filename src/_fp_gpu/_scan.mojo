"""Sequential carry/output recurrences over independent, equal-length rows."""

from max.algorithm import elementwise
from std.utils.coord import Coord
from max.gpu import global_idx
from max.gpu.host import DeviceContext
from std.math import ceildiv
from std.sys.info import size_of
from std.builtin.rebind import downcast, rebind_var
from fp._internal.loops import _indexed
from fp.callables._scan import _Carry
from ._binding import _DeviceBinding, _ValueCapture, _BoundSpace
from fp.arrays._terminals import _position
from ._rows import _Rows, _batch_fits, _write_row
from ._value_codec import _ValueCodec


@fieldwise_init
struct _Sequence[
    B: _DeviceBinding, C: _ValueCodec, Y: _ValueCodec,
    step: def(var C.Value, var B.View.Element) thin -> Tuple[C.Value, Y.Value],
    reverse: Bool, output_origin: MutOrigin,
](Movable):
    """Borrow one domain and write each output at its original position."""
    var source: Self.B.View
    comptime Output = _Rows[Self.Y.Word, Self.output_origin]
    comptime Space = _BoundSpace[Self.Output.address_space]
    var output: Self.Output.AddressSpaceCastType[Self.Space]
    var start: Int
    var width: Int

    @staticmethod
    def advance(
        var carry: _Carry[Self.C.Value], i: Int, sequence: Self,
    ) -> _Carry[Self.C.Value]:
        var index = sequence.start + _position[Self.reverse](i, sequence.width)
        var pair = Self.step(carry.take(), sequence.source._read(index))
        _write_row(Self.Y.encode(carry.replace(pair^)), sequence.output, index)
        return carry^


@inline(.always)
def _scan_row[
    B: _DeviceBinding, S: _DeviceBinding, C: _ValueCodec, Y: _ValueCodec,
    step: def(var C.Value, var B.View.Element) thin -> Tuple[C.Value, Y.Value],
    reverse: Bool,
    fo: MutOrigin, oo: MutOrigin,
](
    inputs: B.DeviceArgs, seeds: S.DeviceArgs,
    final: _Rows[C.Word, fo], output: _Rows[Y.Word, oo],
    width: Int32, batches: Int32, batch: Int,
):
    comptime assert S.View.Element == C.Value
    var initial = S.bind(seeds, batches)
    var carry = _Carry[C.Value](rebind_var[C.Value](initial._read(batch)))
    if width:
        comptime Seq = _Sequence[B, C, Y, step, reverse, oo]
        var sequence = Seq(
            B.bind(inputs, width * batches), output.address_space_cast[Seq.Space](),
            batch * Int(width), Int(width),
        )
        carry = _indexed[_Carry[C.Value], Seq, Never, Seq.advance, 1](
            0, Int(width), sequence, carry^
        )
    _write_row(C.encode(carry.take()), final, batch)


def _scan_batches[
    B: _DeviceBinding, S: _DeviceBinding, C: _ValueCodec, Y: _ValueCodec,
    step: def(var C.Value, var B.View.Element) thin -> Tuple[C.Value, Y.Value],
    reverse: Bool,
](
    inputs: B.DeviceArgs, seeds: S.DeviceArgs, final: _Rows[C.Word], output: _Rows[Y.Word],
    width: Int32, batches: Int32,
):
    var batch = global_idx.x
    if batch < Int(batches):
        _scan_row[B, S, C, Y, step, reverse](inputs, seeds, final, output, width, batches, batch)


def _enqueue_scan_values[
    B: _DeviceBinding, S: _DeviceBinding, C: _ValueCodec, Y: _ValueCodec,
    step: def(var C.Value, var B.View.Element) thin -> Tuple[C.Value, Y.Value],
    reverse: Bool,
    A: ImplicitlyCopyable & RegisterPassable & Deinitable,
    Seeds: ImplicitlyCopyable & RegisterPassable & Deinitable,
    fo: MutOrigin, oo: MutOrigin,
](
    ctx: DeviceContext, inputs: A, seeds: Seeds,
    final: _Rows[C.Word, fo], output: _Rows[Y.Word, oo], length: Int32, batches: Int32,
) raises:
    comptime assert A == B.DeviceArgs and Seeds == S.DeviceArgs

    def scan_row[width: Int, alignment: Int = 1](index: Coord) {var}:
        _scan_row[B, S, C, Y, step, reverse](
            rebind[B.DeviceArgs](inputs), rebind[S.DeviceArgs](seeds),
            final, output, length, batches, Int(index[0])
        )

    elementwise[1](scan_row, Coord(Int(batches)), ctx)


def _enqueue_scan[
    B: _DeviceBinding, S: _DeviceBinding, C: _ValueCodec, Y: _ValueCodec,
    step: def(var C.Value, var B.View.Element) thin -> Tuple[C.Value, Y.Value],
    reverse: Bool,
](
    ctx: DeviceContext, inputs: B.Args, seeds: S.Args,
    final: _Rows[C.Word, _], output: _Rows[Y.Word, _], n: Int, batches: Int,
) raises:
    """Queue one sequential scan per batch with caller-owned contiguous outputs.

    Each seed initializes one sequence. Inputs and seeds must remain immutable
    and disjoint from the written rows through completion. A step is pure and
    non-raising. No regrouping or associativity is required.
    """
    comptime assert C.Size > 0 and Y.Size > 0
    comptime assert S.View.Element == C.Value
    if not _batch_fits(n, batches):
        raise Error("invalid scan dimensions")
    var count = n * batches
    B.validate(inputs, count)
    S.validate(seeds, batches)
    if Int(final.dim[0]()) // C.Size < batches or Int(output.dim[0]()) // Y.Size < count:
        raise Error("scan requires space for every carry and output")
    if count:
        # Compare distances in words so even a large extent cannot overflow
        # when converting to bytes. Both tensors have dense rank-one layouts.
        var a = Int(final.unsafe_ptr())
        var b = Int(output.unsafe_ptr())
        if (a <= b and (b - a) // size_of[Scalar[C.Word]]() < batches * C.Size) or (
            b < a and (a - b) // size_of[Scalar[Y.Word]]() < count * Y.Size
        ):
            raise Error("scan output and final carries overlap")
    comptime if _ValueCapture[B] and _ValueCapture[S]:
        comptime A = downcast[B.Args, ImplicitlyCopyable & RegisterPassable & Deinitable]
        comptime Seeds = downcast[S.Args, ImplicitlyCopyable & RegisterPassable & Deinitable]
        _enqueue_scan_values[B, S, C, Y, step, reverse](
            ctx, rebind[A](inputs), rebind[Seeds](seeds), final, output, Int32(n), Int32(batches)
        )
    else:
        comptime threads = 128
        ctx.enqueue_function[_scan_batches[B, S, C, Y, step, reverse]](
            inputs, seeds, final, output, Int32(n), Int32(batches),
            grid_dim=ceildiv(batches, threads), block_dim=threads,
        )
