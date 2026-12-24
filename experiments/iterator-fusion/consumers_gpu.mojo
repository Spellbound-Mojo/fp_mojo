"""Contiguous warp reductions of sum, count and first extrema on a T4."""

from max.gpu import global_idx, thread_idx, block_idx, grid_dim, WARP_SIZE
from max.gpu.host import DeviceContext
from max.gpu.primitives import warp
from layout import TileTensor, MutTileTensor, row_major
from std.collections import Array
from std.math import ceildiv
from std.sys.info import is_gpu
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from indexed_consumers import Summary, check, observe, workloads
from indexed_pairs import Limit, window


# Device transport only. Count zero identifies the empty product, so no key
# or position needs to be reserved as a sentinel.
comptime Width = 6
comptime Words = Array[Int64, Width]
comptime Rows = 2 * (Limit // WARP_SIZE) + 1
comptime Layout = row_major[Rows * Width]()
comptime Output = row_major[2 * Width]()


def pack(value: Summary.Value) -> Words:
    var words: Words = [Int64(value[0][0]), Int64(value[0][1]), 0, 0, 0, 0]
    comptime for i in range(2):
        if value[1][i]:
            var hit = value[1][i].value()
            words[2 + i * 2] = Int64(hit[0])
            words[3 + i * 2] = Int64(hit[1])
    return words^


def unpack(words: Words) -> Summary.Value:
    if words[1] == 0:
        return Summary.empty()
    var low = Optional((Int(words[2]), Int(words[3])))
    var high = Optional((Int(words[4]), Int(words[5])))
    return ((Int(words[0]), Int(words[1])), (low^, high^))


def reduce_groups(
    scratch: MutTileTensor[DType.int64, type_of(Layout), MutAnyOrigin],
    answer: MutTileTensor[DType.int64, type_of(Output), MutAnyOrigin],
    left: Int64, right: Int64, n: Int32, source: Int32, target: Int32,
):
    comptime assert is_gpu() and WARP_SIZE == 32 and scratch.flat_rank == 1
    comptime assert answer.flat_rank == 1
    var i = global_idx.x
    var words = pack(Summary.empty())
    if i < Int(n):
        if source < 0:
            var values = window(Int(left), Int(right), Int(n))
            words = pack(observe(i, values[i]))
        else:
            comptime for k in range(Width):
                words[k] = scratch[(Int(source) + i) * Width + k]
    # Every lane shuffles, including padding lanes. Merge adjacent segments
    # from left to right. A high-to-low shuffle tree could reorder tied keys.
    comptime for level in range(5):
        comptime step = 1 << level
        var later = words.copy()
        comptime for k in range(Width):
            later[k] = warp.shuffle_down(words[k], UInt32(step))
        if thread_idx.x % (2 * step) == 0:
            words = pack(Summary.combine(unpack(words), unpack(later)))
    if thread_idx.x == 0:
        comptime for k in range(Width):
            if grid_dim.x == 1:
                answer[k] = words[k]
            else:
                scratch[(Int(target) + block_idx.x) * Width + k] = words[k]


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("the product reduction requires a GPU")
    print(ctx.device().get_name(), ctx.api())
    var storage = ctx.enqueue_create_buffer[DType.int64](Rows * Width)
    var scratch = TileTensor(storage, Layout)
    var final_rows = ctx.enqueue_create_buffer[DType.int64](2 * Width)
    var answer = TileTensor(final_rows, Output)
    var sentinel = Int64(1 << 50)
    for data in workloads():
        var expected = check(data)
        var values = data.view()
        var n = len(values)
        if n == 0:
            assert_equal(expected, Summary.empty())
            continue
        storage.enqueue_fill(sentinel)
        final_rows.enqueue_fill(sentinel)
        ctx.synchronize()
        var source = -1
        var target = 0
        var count = n
        var begin = perf_counter_ns()
        while True:
            # One stream orders launches. Each level writes fresh rows after
            # its entire input region, leaving the final guard row untouched.
            var blocks = ceildiv(count, WARP_SIZE)
            assert_true(target + blocks < Rows)
            ctx.enqueue_function[reduce_groups](
                scratch, answer, Int64(values.left.start), Int64(values.right.start), Int32(count),
                Int32(source), Int32(target), grid_dim=blocks, block_dim=WARP_SIZE,
            )
            source = target
            target += blocks
            count = blocks
            if count == 1:
                break
        ctx.synchronize()
        var end = perf_counter_ns()
        # Read back only the final row and its guard, independent of input size.
        with final_rows.map_to_host() as mapped:
            var readable = perf_counter_ns()
            var result = TileTensor(mapped, Output)
            var wanted = pack(expected)
            for k in range(Width):
                assert_equal(result[k], wanted[k])
                assert_equal(result[Width + k], sentinel)
            print("items", n, "rows", target, "reduce_ns", end - begin, "map_ns", readable - end)
        # Validate the scratch boundary separately from result readback.
        with storage.map_to_host() as mapped:
            var partials = TileTensor(mapped, Layout)
            for k in range(Width):
                assert_equal(partials[source * Width + k], sentinel)
    print("product device: ok")
