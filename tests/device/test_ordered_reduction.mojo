"""An additional monoid uses the shared executor without changing its sources."""

from max.gpu import global_idx, lane_id, WARP_SIZE
from max.gpu.host import DeviceContext
from layout import MutTileTensor, TileTensor, row_major
from std.testing import assert_equal
from fp.algebra import BoolAllMonoid
from fp.algebra._parallel import _ParallelMonoid
from _fp_gpu._reduction import _ReductionCodec, _ordered_reduce


struct AllExecution(_ParallelMonoid):
    comptime Algebra = BoolAllMonoid


struct AllCodec(_ReductionCodec):
    comptime Execution = AllExecution
    comptime Word = DType.uint32
    comptime Size = 1

    @staticmethod
    def encode(var value: Bool) -> Self.Words:
        return [UInt32(value)]

    @staticmethod
    def decode(words: Self.Words) -> Bool:
        return Bool(words[0])


comptime Layout = row_major[5]()


def reduce_groups(
    output: MutTileTensor[.uint32, type_of(Layout), MutUnsafeUntrackedOrigin],
    count: Int32, rejected: Int32,
):
    comptime assert output.flat_rank == 1
    var i = global_idx.x
    var x = BoolAllMonoid.empty()
    if i < Int(count):
        x = i != Int(rejected)
    var result = _ordered_reduce[AllCodec](AllCodec.encode(x))
    if lane_id() == 0:
        output[i // WARP_SIZE] = result[0]


def main() raises:
    assert_equal(AllCodec.decode(AllCodec.encode(BoolAllMonoid.empty())), True)
    assert_equal(AllCodec.decode(AllCodec.encode(False)), False)
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("ordered lane reduction requires a GPU")
    var output = ctx.enqueue_create_buffer[.uint32](5)
    for count in [0, 1, 31, 32, 33, 63, 64, 65, 127, 128]:
        for rejected in [-1, 0, 31, 32, 63, 64, 127]:
            output.enqueue_fill(UInt32(91))
            # Four warps in one block catch a thread-index/lane-index mixup.
            ctx.enqueue_function[reduce_groups](
                TileTensor(output, Layout), Int32(count), Int32(rejected),
                grid_dim=1, block_dim=128,
            )
            ctx.synchronize()
            with output.map_to_host() as mapped:
                var result = TileTensor(mapped, Layout)
                comptime assert result.flat_rank == 1
                for group in range(4):
                    var excluded = group * 32 <= rejected < min((group + 1) * 32, count)
                    assert_equal(result[group], UInt32(not excluded))
                assert_equal(result[4], UInt32(91))
