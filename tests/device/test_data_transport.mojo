"""Device-resident values, launch arguments and shuffle transport are separate contracts."""

from layout import TileTensor, MutTileTensor, row_major
from max.gpu.host import DeviceContext
from std.builtin.device_passable import DevicePassable
from std.memory import ImmPointer
from std.testing import assert_equal
from fp.data import Err, Ok, Result
from fp.algebra import Monoid, OptionalMonoid
from fp.arrays import ParallelMonoid
from fp.algebra._accumulation import _Combine
from fp.algebra._result_accumulation import _FirstError, _ResultAccumulator
from _fp_gpu._binding import _LaunchPair, _MappedBinding
from _fp_gpu._indexed_reduction import _ReductionSchedule, _enqueue_reduction
from _fp_gpu._reduction import _Encoded
from support.codecs import _ProductCodec
from _fp_gpu._tagged import _OptionalWords, _ResultWords
from test_bound_sources import Generated
from test_ordered_reduction import Count


comptime Pair = _ProductCodec[Count, Count]
comptime Fold = _ResultAccumulator[_Combine[Pair.Execution.Algebra], _FirstError[UInt32]]


struct Stored(Monoid):
    # Only already independent data may be reduced. Keep the canonical
    # first-error policy and success combination of the ordered accumulator.
    comptime Value = Fold.Acc
    comptime Error = Fold.Error

    @staticmethod
    def empty() -> Self.Value:
        return Fold.start()

    @staticmethod
    def combine(var left: Self.Value, var right: Self.Value) -> Self.Value:
        return Fold.combine(left^, right^)


struct Checked(ParallelMonoid):
    comptime Algebra = Stored


struct Present(ParallelMonoid):
    comptime Algebra = OptionalMonoid[Count.Execution.Algebra]


comptime Maybe = _Encoded[Present, _OptionalWords[Count.Encoding]]
comptime Outcome = _Encoded[Checked, _ResultWords[Pair.Encoding, Count.Encoding]]
comptime Summary = _ProductCodec[Maybe, Outcome]
comptime Value = Summary.Execution.Algebra.Value
comptime Layout = row_major[Summary.Size]()


def launch(
    maybe: Optional[UInt32], pair: _LaunchPair[UInt32, UInt32], encoded: Outcome.Words,
    output: MutTileTensor[.uint32, type_of(Layout), MutUnsafeUntrackedOrigin],
):
    comptime assert output.flat_rank == 1
    var value = Outcome.decode(encoded)
    if value.is_ok():
        value = Ok((pair.first, pair.second))
    var words = Summary.encode((maybe, value^))
    comptime for k in range(Summary.Size):
        output[k] = words[k]


def capture(x: Int32) -> Int:
    return Int(x)


def observe(first: Int, var i: Int32) -> Value:
    var present: Optional[UInt32] = None
    if i % 2 == 0:
        present = UInt32(1)
    var result: Stored.Value = Ok((UInt32(1), UInt32(i % 2)))
    if Int(i) >= first:
        result = Err(UInt32.max - UInt32(i))
    return (present^, result^)


def main() raises:
    comptime assert conforms_to(Optional[UInt32], DevicePassable)
    comptime assert not conforms_to(Stored.Value, DevicePassable)
    comptime assert not conforms_to(Pair.Execution.Algebra.Value, DevicePassable)
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("data transport requires an accelerator")
    var answer = ctx.enqueue_create_buffer[.uint32](Summary.Size)
    var tensor = TileTensor(answer, Layout)
    for bit in range(4):
        var item: Optional[UInt32] = None
        if bit % 2 == 1:
            item = UInt32(0)
        var result: Stored.Value = Ok((UInt32(0), UInt32(1)))
        if bit >= 2:
            result = Err(UInt32.max)
        var words = Outcome.encode(result^)
        if bit >= 2:
            assert_equal(words[2], UInt32(0))
            words[2] = 77  # Inactive success data must not affect an error.
        ctx.enqueue_function[launch](
            item, _LaunchPair(UInt32(1), UInt32(0)), words, tensor, grid_dim=1, block_dim=1,
        )
        ctx.synchronize()
        with answer.map_to_host() as mapped:
            var values = TileTensor(mapped, Layout)
            assert_equal(values[0], UInt32(bit % 2))
            assert_equal(values[1], UInt32(0))
            assert_equal(values[2], UInt32(bit >= 2))
            assert_equal(values[3], UInt32.max if bit >= 2 else UInt32(1))
            assert_equal(values[4], UInt32(0))

    comptime n = 1025
    var scratch = ctx.enqueue_create_buffer[.uint32](_ReductionSchedule(n).rows * Summary.Size)
    var source = Generated.Args(0, n)
    for first in [0, 31, 32, 33, 1024, n]:
        var at = Int32(first)
        comptime Source = _MappedBinding[
            Generated, Int32, Int, Value, capture, observe, origin_of(source), origin_of(at)
        ]
        var args = Source.operands(ImmPointer(to=source), ImmPointer(to=at))
        _enqueue_reduction[Summary, Source](ctx, args, scratch, answer, n)
        ctx.synchronize()
        with answer.map_to_host() as mapped:
            var values = TileTensor(mapped, Layout)
            assert_equal(values[0], UInt32(1))
            assert_equal(values[1], UInt32(513))
            assert_equal(values[2], UInt32(first < n))
            assert_equal(values[3], UInt32.max - UInt32(first) if first < n else UInt32(n))
            assert_equal(values[4], UInt32(0 if first < n else n // 2))
