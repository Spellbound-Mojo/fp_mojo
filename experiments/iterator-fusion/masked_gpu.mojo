"""Check the explicit T4 traversal against independent ordered results."""

from max.gpu.host import DeviceContext
from layout import TileTensor, row_major
from std.builtin.device_passable import DevicePassable
from std.collections import Array
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from fp.iteration._sources import _SpanView
from support.selection import _cpu, _packed, _scalar, _Query, _SelectionStrategy
from fp.iteration._selection_plan import _SelectionOutput as Operation
from fp.iteration._selection_views import _select
from fp.iteration._lanes import AtLeast
from support.lanes import _BitAnd, _Minimum, _Then
from fp.iteration._selection import _Rule, _SelectionRule
from indexed_pairs import Limit
from masked_inputs import Below, Guard, Sample, Sentinel, below, shapes
from _fp_gpu.selection import Workspace
from fp_gpu import resident


# Only this client reserves and checks extra storage after each buffer.
comptime Capacity = Limit + Guard
comptime Data = row_major[Capacity]()
comptime Result = row_major[1 + Guard]()


# Kernel arguments retain their native device representation. Bind the
# runtime operands to the shared operations inside the active thread.
comptime Limits = Array[Int32, 2]
comptime Settings = Array[Int32, 3]
comptime Capped = _Rule[AtLeast[.int32], _Minimum[.int32]]
comptime CappedBits = _Rule[AtLeast[.int32], _Then[_Minimum[.int32], _BitAnd[.int32]]]


@inline(.always)
def capped(limits: Limits) -> Capped:
    return _Rule(AtLeast(limits[0]), _Minimum(limits[1]))


@inline(.always)
def capped_bits(settings: Settings) -> CappedBits:
    var project = _Then(_Minimum(settings[1]), _BitAnd(settings[2]))
    return _Rule(AtLeast(settings[0]), project^)


def run[
    op: Operation, A: DevicePassable & Copyable & Deinitable,
    R: _SelectionRule, bind: def(A) thin -> R,
](
    ctx: DeviceContext, data: Sample, name: String, args: A
) raises:
    var n = len(data.values)
    if n == 0:
        assert_equal(data.count, 0)
        assert_equal(data.total, Int64(0))
        return
    comptime Work = Workspace[op, DType.int32]
    # The root of a sum writes only the answer. Check its unused scratch
    # slot in addition to the guard region after that slot.
    comptime guard_rows = Guard + Int(not Work.Plan.HasVector)
    comptime slots = Work.Schedule(Limit).rows + guard_rows
    var plan = Work.schedule(n)
    assert_true(plan.rows + guard_rows <= slots)
    for i in range(len(plan)):
        ref level = plan.levels[i]
        var used = level.groups if not Work.Plan.HasVector else level.count
        assert_true(level.target + used <= slots - Guard)
    var work = Work.allocate(
        ctx, Limit, min_scratch=slots, min_answer=1 + Guard, min_output=Capacity,
    )
    assert_equal(len(work.scratch), slots)
    assert_equal(len(work.answer), 1 + Guard)
    comptime if Work.Plan.HasVector:
        assert_equal(len(work.output), Capacity)
    else:
        comptime assert type_of(work.output) == type_of(None)
    var host = ctx.enqueue_create_host_buffer[DType.int32](Capacity)
    var input = ctx.enqueue_create_buffer[DType.int32](Capacity)
    var src = TileTensor(host, Data)
    for i in range(Capacity):
        src[i] = data.values[i] if i < n else Int32(Sentinel)
    work.scratch.enqueue_fill(Int64(Sentinel))
    work.answer.enqueue_fill(Int64(Sentinel))
    comptime if Work.Plan.HasVector:
        work.output.enqueue_fill(Scalar[Work.Written](Sentinel))
    ctx.synchronize()
    var begin = perf_counter_ns()
    ctx.enqueue_copy(input, host)
    ctx.synchronize()
    var copied = perf_counter_ns()
    var source_view = resident(input)
    work._enqueue_bound[type_of(source_view).B, A, R, bind](ctx, source_view^._take(), args, n)
    ctx.synchronize()
    var end = perf_counter_ns()
    var readable: type_of(end)
    with work.answer.map_to_host() as mapped:
        comptime if Work.Plan.HasVector:
            with work.output.map_to_host() as result:
                readable = perf_counter_ns()
                var output = TileTensor(result, Data)
                for i in range(n + Guard):
                    comptime if op == .compact:
                        assert_equal(rebind[Int32](output[i]), data.packed[i])
                    else:
                        assert_equal(rebind[Int64](output[i]), data.prefix[i])
        else:
            readable = perf_counter_ns()
        var answer = TileTensor(mapped, Result)
        var expected = Int64(data.count) if Work.Plan.Rank else data.total
        assert_equal(answer[0], expected)
        for i in range(1, 1 + Guard):
            assert_equal(answer[i], Int64(Sentinel))
    with work.scratch.map_to_host() as mapped:
        var scratch = TileTensor(mapped, row_major[slots]())
        for i in range(plan.rows, plan.rows + guard_rows):
            assert_equal(scratch[i], Int64(Sentinel))
    if n == Limit:
        print(name, data.upper, data.count, copied - begin, end - copied, readable - end)


def check_host[S: _SelectionStrategy](query: _Query[S], data: Sample) raises:
    """Use the same operands for each CPU traversal and the kernel launches."""
    comptime assert S.Rule.Input == DType.int32
    var packed = List[Scalar[S.Rule.Output]](length=len(data.packed), fill=Sentinel)
    var prefix = List[Int64](length=len(data.prefix), fill=Sentinel)
    assert_equal(query.count(), data.count)
    assert_equal(query.total(), data.total)
    assert_equal(query.scan(prefix), data.total)
    assert_equal(query.compact(packed), data.count)
    assert_equal(prefix, data.prefix)
    for i in range(len(packed)):
        assert_equal(rebind[Int32](packed[i]), data.packed[i])


def check[
    A: DevicePassable & Copyable & Deinitable, R: _SelectionRule, bind: def(A) thin -> R,
](ctx: DeviceContext, data: Sample, args: A) raises:
    comptime assert R.Input == DType.int32
    var values = Span(data.values)
    var inputs = rebind[Span[Scalar[R.Input], type_of(values).origin]](values)
    var positions = _select(_SpanView(inputs), bind(args))
    check_host(_scalar(positions.copy()), data)
    check_host(_cpu(positions.copy()), data)
    check_host(_packed[8](positions^), data)
    run[.compact, A, R, bind](ctx, data, "compact", args)
    run[.total, A, R, bind](ctx, data, "total", args)
    run[.scan, A, R, bind](ctx, data, "scan", args)


def projected(ctx: DeviceContext, n: Int, bits: Bool) raises:
    # Start with empty outputs and guards. Include accepted zeros, clipped
    # maxima and rejections on both sides of warp boundaries.
    var data = Sample(n, -128)
    data.upper = 0
    var inputs: List[Int32] = [-2147483648, 0, 3, 2147483647, -1]
    for i in range(n):
        var x = inputs[i % len(inputs)]
        data.values[i] = x
        if x >= 0:
            var y = min(x, Int32(7))
            if bits:
                y &= Int32(5)
            data.packed[data.count] = y
            data.count += 1
            data.total += Int64(y)
        data.prefix[i] = data.total
    if bits:
        check[Settings, CappedBits, capped_bits](ctx, data, [data.upper, 7, 5])
    else:
        check[Limits, Capped, capped](ctx, data, [data.upper, 7])


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("the masked experiment requires a GPU")
    print(ctx.device().get_name(), ctx.api())
    for spec in shapes():
        var data = Sample(spec[0], spec[1])
        check[Int32, Below, below](ctx, data, data.upper)
    for n in [0, 1, 2, 31, 32, 33, 1025, 32769, Limit - 1]:
        projected(ctx, n, False)
        projected(ctx, n, True)
    # Cross two warp boundaries with totals outside the signed 32-bit range.
    # A constant sequence gives an independent closed form for every prefix.
    var extremes: List[Int32] = [-2147483648, 2147483646]
    for value in extremes:
        var data = Sample(1025, 128)
        data.upper = 2147483647
        for i in range(len(data.values)):
            data.values[i] = value
            data.packed[i] = value
            data.prefix[i] = Int64(value) * Int64(i + 1)
        data.total = Int64(value) * Int64(len(data.values))
        check[Int32, Below, below](ctx, data, data.upper)
    print("masked device: ok")
