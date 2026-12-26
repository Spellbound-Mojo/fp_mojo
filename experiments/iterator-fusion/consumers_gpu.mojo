"""Contiguous warp reductions of sum, count and first extrema on a T4."""

from max.gpu.host import DeviceContext
from layout import TileTensor, row_major
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from indexed_consumers import Summary, Observations, observations, check, observe, workloads
from indexed_pairs import Limit, window
from _fp_gpu._indexed_reduction import _ReductionSchedule, _enqueue_reduction
from fp.algebra._parallel import _ParallelMonoid
from _fp_gpu._reduction import _ReductionCodec
from _fp_gpu._binding import _DeviceBinding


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
comptime Plan = _ReductionSchedule
# Include the final answer in the capacity check and one more guard row.
comptime Rows = Plan(Limit).rows + 2
comptime Layout = row_major[Rows * Width]()
comptime Output = row_major[2 * Width]()


struct SummarySource(_DeviceBinding):
    comptime Args = SIMD[.int64, 2]
    comptime View = Observations

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        # Input checks in the workload establish the algebra's exact domain.
        # This native launch boundary checks only range-window construction.
        if n < 0 or Int(args[0]) > Int.max - n or Int(args[1]) > Int.max - n:
            raise Error("device range window has an unrepresentable endpoint")

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        return observations(window(Int(args[0]), Int(args[1]), Int(n)))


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
    var final_rows = ctx.enqueue_create_buffer[DType.int64](2 * Width)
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
            assert_true(plan.levels[i].target + plan.levels[i].groups < Rows)
        _enqueue_reduction[SummaryCodec, SummarySource](
            ctx, SIMD[.int64, 2](Int64(values.left.start), Int64(values.right.start)),
            storage, final_rows, n,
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
