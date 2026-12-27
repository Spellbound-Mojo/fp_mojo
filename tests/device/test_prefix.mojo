"""Bounded affine composition distinguishes prefix order from traversal order."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.memory import ImmPointer
from std.testing import assert_equal, assert_true
from fp.algebra import Monoid
from fp.algebra._parallel import _ParallelMonoid
from _fp_gpu._binding import _MappedBinding
from _fp_gpu._prefix import _PrefixSchedule, _enqueue_prefix
from _fp_gpu._reduction import _Encoded
from _fp_gpu._value_codec import _ValueCodec
from test_bound_sources import Generated


struct Affine(Monoid):
    comptime Value = SIMD[.uint32, 2]
    comptime Error = Never

    @staticmethod
    def empty() -> Self.Value:
        return Self.Value(1, 0)

    @staticmethod
    def combine(var left: Self.Value, var right: Self.Value) -> Self.Value:
        # Apply left first, then right. Arithmetic is exact before reduction.
        return Self.Value(left[0] * right[0], left[1] * right[0] + right[1]) % 251


struct Composition(_ParallelMonoid):
    # Functions over residues modulo 251. All intermediates fit UInt32.
    comptime Algebra = Affine


struct AffineWords(_ValueCodec):
    comptime Value = Affine.Value
    comptime Word = DType.uint32
    comptime Size = 2

    @staticmethod
    def encode(var value: Affine.Value) -> Self.Words:
        return [value[0], value[1]]

    @staticmethod
    def decode(words: Self.Words) -> Affine.Value:
        return Affine.Value(words[0], words[1])


comptime Codec = _Encoded[Composition, AffineWords]


def offset(seed: UInt32) -> UInt32:
    return seed


def transform(seed: UInt32, var position: Int32) -> Affine.Value:
    var i = UInt32(position)
    return Affine.Value(2 + i % 7, (i + seed) % 251)


def check[reverse: Bool, exclusive: Bool](ctx: DeviceContext) raises:
    comptime batches = 3
    comptime limit = 1025
    comptime sentinel = UInt32(999)
    var scratch = ctx.enqueue_create_buffer[.uint32](_PrefixSchedule(limit).rows * batches * 2 + 1)
    var answer = ctx.enqueue_create_buffer[.uint32](batches * 2 + 1)
    var output = ctx.enqueue_create_buffer[.uint32](limit * batches * 2 + 1)
    var src = Generated.Args(0, limit * batches)
    var seed = UInt32(5)
    comptime Source = _MappedBinding[
        Generated, UInt32, UInt32, Affine.Value, offset, transform,
        origin_of(src), origin_of(seed),
    ]
    var args = Source.operands(ImmPointer(to=src), ImmPointer(to=seed))
    for n in [0, 1, 2, 31, 32, 33, 63, 65, 1023, 1024, 1025]:
        output.enqueue_fill(sentinel)
        answer.enqueue_fill(sentinel)
        scratch.enqueue_fill(sentinel)
        _enqueue_prefix[Codec, Source, reverse, exclusive](
            ctx, args, scratch, answer, output, n, batches,
        )
        ctx.synchronize()
        with output.map_to_host() as rows:
            with answer.map_to_host() as totals:
                var result = TileTensor(rows, row_major(len(output)))
                var final = TileTensor(totals, row_major(len(answer)))
                for batch in range(batches):
                    var scale = 1
                    var bias = 0
                    for step in range(n):
                        var at = batch * n + (n - 1 - step if reverse else step)
                        var a = 2 + at % 7
                        var b = (at + 5) % 251
                        var old_scale = scale
                        var old_bias = bias
                        bias = (scale * b + bias if reverse else bias * a + b) % 251
                        scale = scale * a % 251
                        assert_equal(result[at * 2], UInt32(old_scale if exclusive else scale))
                        assert_equal(result[at * 2 + 1], UInt32(old_bias if exclusive else bias))
                    assert_equal(final[2 * batch], UInt32(scale))
                    assert_equal(final[2 * batch + 1], UInt32(bias))
                assert_equal(result[n * batches * 2], sentinel)
                assert_equal(final[batches * 2], sentinel)
        with scratch.map_to_host() as temp:
            var data = TileTensor(temp, row_major(len(scratch)))
            assert_equal(data[_PrefixSchedule(n).rows * batches * 2], sentinel)

    var short = ctx.enqueue_create_buffer[.uint32](_PrefixSchedule(limit).rows * batches * 2 - 1)
    short.enqueue_fill(sentinel)
    output.enqueue_fill(sentinel)
    answer.enqueue_fill(sentinel)
    var failed = False
    try:
        _enqueue_prefix[Codec, Source, reverse, exclusive](
            ctx, args, short, answer, output, limit, batches,
        )
    except:
        failed = True
    assert_true(failed)
    ctx.synchronize()
    with short.map_to_host() as rows:
        assert_equal(TileTensor(rows, row_major(len(short)))[0], sentinel)
    with output.map_to_host() as rows:
        assert_equal(TileTensor(rows, row_major(len(output)))[0], sentinel)
    with answer.map_to_host() as rows:
        assert_equal(TileTensor(rows, row_major(len(answer)))[0], sentinel)


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("prefix test requires an accelerator")
    comptime for mode in range(4):
        check[mode >= 2, mode % 2 == 1](ctx)
