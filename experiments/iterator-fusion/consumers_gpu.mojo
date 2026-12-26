"""Contiguous warp reductions of sum, count and first extrema on a T4."""

from max.gpu import global_idx, thread_idx, block_idx, grid_dim, WARP_SIZE
from max.gpu.host import DeviceContext
from layout import TileTensor, MutTileTensor, row_major
from std.sys.info import is_gpu
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from indexed_consumers import Summary, check, observe, workloads
from indexed_pairs import Limit, window
from fp.iteration._warp_plan import WarpPlan
from fp.algebra._parallel import _ParallelMonoid
from _fp_gpu._reduction import _ReductionCodec, _ordered_reduce


struct SummaryExecution(_ParallelMonoid):
    # The checked workloads bound counts and sums by Limit. Int keys have a
    # total order; adjacent segment merges retain the first extrema on ties.
    comptime Algebra = Summary


struct SummaryCodec(_ReductionCodec):
    # Transport only. Reachable summaries have both extrema iff count > 0;
    # count zero encodes absence without reserving any key or position.
    comptime Execution = SummaryExecution
    comptime Word = DType.int64
    comptime Size = 6

    @staticmethod
    def encode(var value: Summary.Value) -> Self.Words:
        var words: Self.Words = [Int64(value[0][0]), Int64(value[0][1]), 0, 0, 0, 0]
        comptime for i in range(2):
            if value[1][i]:
                var hit = value[1][i].value()
                words[2 + i * 2] = Int64(hit[0])
                words[3 + i * 2] = Int64(hit[1])
        return words^

    @staticmethod
    def decode(words: Self.Words) -> Summary.Value:
        if words[1] == 0:
            return Summary.empty()
        var low = Optional((Int(words[2]), Int(words[3])))
        var high = Optional((Int(words[4]), Int(words[5])))
        return ((Int(words[0]), Int(words[1])), (low^, high^))


comptime Width = SummaryCodec.Size
comptime Plan = WarpPlan[WARP_SIZE, Limit, False]
# Include the final answer in the capacity check and one more guard row.
comptime Rows = Plan(Limit).rows + 2
comptime Layout = row_major[Rows * Width]()
comptime Output = row_major[2 * Width]()


def reduce_groups(
    scratch: MutTileTensor[DType.int64, type_of(Layout), MutAnyOrigin],
    answer: MutTileTensor[DType.int64, type_of(Output), MutAnyOrigin],
    left: Int64, right: Int64, n: Int32, source: Int32, target: Int32,
):
    comptime assert is_gpu() and WARP_SIZE == 32 and scratch.flat_rank == 1
    comptime assert answer.flat_rank == 1
    var i = global_idx.x
    var words = SummaryCodec.encode(Summary.empty())
    if i < Int(n):
        if source < 0:
            var values = window(Int(left), Int(right), Int(n))
            words = SummaryCodec.encode(observe(i, values[i]))
        else:
            comptime for k in range(Width):
                words[k] = scratch[(Int(source) + i) * Width + k]
    words = _ordered_reduce[SummaryCodec](words^)
    if thread_idx.x == 0:
        comptime for k in range(Width):
            if grid_dim.x == 1:
                answer[k] = words[k]
            else:
                scratch[(Int(target) + block_idx.x) * Width + k] = words[k]


def main() raises:
    # The codec is total on the reachable Summary domain, including absence,
    # extreme keys and tied observations. Its transport must not pick winners.
    var identity = Summary.empty()
    assert_equal(SummaryCodec.decode(SummaryCodec.encode(identity.copy())), identity)
    for key in [Int.min, -1, 0, Int.max]:
        var value = observe(0, key)
        assert_equal(SummaryCodec.decode(SummaryCodec.encode(value.copy())), value)
    var tied = Summary.combine(observe(31, 7), observe(32, 7))
    assert_equal(SummaryCodec.decode(SummaryCodec.encode(tied.copy())), tied)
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
        assert_true(0 < n <= Limit)
        var plan = Plan(n)
        var begin = perf_counter_ns()
        for i in range(len(plan)):
            ref level = plan.levels[i]
            assert_true(level.target + level.groups < Rows)
            ctx.enqueue_function[reduce_groups](
                scratch, answer, Int64(values.left.start), Int64(values.right.start),
                Int32(level.count), Int32(level.source), Int32(level.target),
                grid_dim=level.groups, block_dim=WARP_SIZE,
            )
        ctx.synchronize()
        var end = perf_counter_ns()
        # Read back only the final row and its guard, independent of input size.
        with final_rows.map_to_host() as mapped:
            var readable = perf_counter_ns()
            var result = TileTensor(mapped, Output)
            var wanted = SummaryCodec.encode(expected.copy())
            for k in range(Width):
                assert_equal(result[k], wanted[k])
                assert_equal(result[Width + k], sentinel)
            print("items", n, "rows", plan.rows + 1, "reduce_ns", end - begin, "map_ns", readable - end)
        # Validate the scratch boundary separately from result readback.
        with storage.map_to_host() as mapped:
            var partials = TileTensor(mapped, Layout)
            for k in range(Width):
                assert_equal(partials[plan.rows * Width + k], sentinel)
    print("product device: ok")
