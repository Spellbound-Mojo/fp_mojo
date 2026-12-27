"""Compare consecutive head flags and first-on-tie prefixes across groups."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal
from fp.iteration._segments import _Flagged
from fp.iteration._views import _Stride, _ZipView
from _fp_gpu._binding import _DeviceBinding
from _fp_gpu._prefix import _PrefixSchedule, _enqueue_prefix
from _fp_gpu._reduction import _SegmentCodec
from indexed_pairs import Limit
from indexed_segments import Keys, amount, inputs
from indexed_consumers import Low
from consumers_gpu import ExtremumCodec


def entry(var key: Int, var position: Int) -> Tuple[Int, Low.Value]:
    return (key, Optional((position, amount(position))))


comptime Records = _ZipView[Keys, _Stride, Tuple[Int, Low.Value], entry]
comptime Codec = _SegmentCodec[ExtremumCodec[True]]


struct Source(_DeviceBinding):
    comptime Args = SIMD[.int32, 2]
    comptime View = _Flagged[Records, Int, Low]

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        if not (0 <= args[0] <= Limit and 1 <= args[1] <= Limit and 0 <= n <= Limit):
            raise Error("invalid run parameters")

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        var start = Int(args[0])
        return Self.View(Records(Keys(start, Int(n), Int(args[1])), _Stride(start, Int(n), 1)))


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("segmented prefixes require a GPU")
    comptime width = Codec.Size
    var scratch = ctx.enqueue_create_buffer[.int64](_PrefixSchedule(Limit).rows * width)
    var answer = ctx.enqueue_create_buffer[.int64](width)
    var output = ctx.enqueue_create_buffer[.int64](Limit * width + 1)
    for keys in inputs():
        var n = len(keys)
        var args = Source.Args(Int32(keys.start), Int32(keys.width))
        output.enqueue_fill(Int64(999))
        _enqueue_prefix[Codec, Source, False, False](ctx, args, scratch, answer, output, n)
        ctx.synchronize()
        with output.map_to_host() as mapped:
            var rows = TileTensor(mapped, row_major(len(output)))
            var best = keys.start
            for i in range(n):
                var pos = keys.start + i
                if pos % keys.width == 0 or amount(pos) < amount(best):
                    best = pos
                var expected = Codec.encode((True, Optional((best, amount(best)))))
                for k in range(width):
                    assert_equal(rows[i * width + k], expected[k])
            assert_equal(rows[n * width], Int64(999))
