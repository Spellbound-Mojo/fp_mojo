"""Contiguous warp reductions of sum, count and first extrema on a T4."""

from max.gpu.host import DeviceContext
from layout import TileTensor, row_major
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from indexed_consumers import Extremum, Summary, Observations, observations, check, observe, workloads
from indexed_pairs import Limit, window
from _fp_gpu._indexed_reduction import _ReductionSchedule, _enqueue_reduction
from fp.algebra._parallel import _ParallelMonoid
from _fp_gpu._reduction import _ProductCodec, _ReductionCodec
from fp.algebra import IntSumMonoid
from _fp_gpu._binding import _DeviceBinding


struct TotalExecution(_ParallelMonoid):
    # The workload bounds each count and every partial sum by the input
    # size and the maximum absolute contribution.
    comptime Algebra = IntSumMonoid


struct TotalCodec(_ReductionCodec):
    comptime Execution = TotalExecution
    comptime Word = DType.int64
    comptime Size = 1

    @staticmethod
    def encode(var value: Int) -> Self.Words:
        comptime assert Int.max == Int(Int64.max)
        return [Int64(value)]

    @staticmethod
    def decode(words: Self.Words) -> Int:
        return Int(words[0])


struct ExtremumExecution[minimum: Bool](_ParallelMonoid):
    # Integer keys are totally ordered. Keep the earlier position on ties.
    comptime Algebra = Extremum[Self.minimum]


struct ExtremumCodec[minimum: Bool](_ReductionCodec):
    comptime Execution = ExtremumExecution[Self.minimum]
    comptime Word = DType.int64
    comptime Size = 3

    @staticmethod
    def encode(var value: Optional[Tuple[Int, Int]]) -> Self.Words:
        if value:
            var hit = value.value()
            return [1, Int64(hit[0]), Int64(hit[1])]
        return [0, 0, 0]

    @staticmethod
    def decode(words: Self.Words) -> Optional[Tuple[Int, Int]]:
        if words[0] == 0:
            return None
        return Optional((Int(words[1]), Int(words[2])))


comptime SummaryCodec = _ProductCodec[
    _ProductCodec[TotalCodec, TotalCodec],
    _ProductCodec[ExtremumCodec[True], ExtremumCodec[False]],
]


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
    comptime assert SummaryCodec.Execution.Algebra == Summary
    var independent: Summary.Value = ((5, 1), (None, Optional((3, 5))))
    assert_equal(SummaryCodec.decode(SummaryCodec.encode(independent.copy())), independent)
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
