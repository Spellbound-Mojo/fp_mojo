"""Stable selection and exact integer scans over device-resident input."""

from max.gpu import global_idx, thread_idx, block_idx, grid_dim, WARP_SIZE
from max.gpu.host import DeviceContext
from max.gpu.primitives import warp
from layout import TileTensor, MutTileTensor, row_major
from std.math import ceildiv
from std.sys.info import is_gpu
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from fp.iteration._masked import _selected, _term
from indexed_pairs import Limit
from masked_inputs import Guard, Operation, Sample, Sentinel, shapes


comptime Capacity = Limit + Guard
comptime Slots = Limit + Limit // 16 + Guard
comptime Data = row_major[Capacity]()
comptime Space = row_major[Slots]()
comptime Result = row_major[1 + Guard]()
comptime Values = MutTileTensor[DType.int32, type_of(Data), MutAnyOrigin]
comptime Prefixes = MutTileTensor[DType.int64, type_of(Data), MutAnyOrigin]
comptime Work = MutTileTensor[DType.int64, type_of(Space), MutAnyOrigin]
comptime Final = MutTileTensor[DType.int64, type_of(Result), MutAnyOrigin]


def local_totals[op: Operation](
    inputs: Values, scratch: Work, answer: Final,
    upper: Int32, count: Int32, source: Int32, previous: Int32, target: Int32,
):
    comptime assert is_gpu() and WARP_SIZE == 32
    var i = global_idx.x
    var x = Int64(0)
    if i < Int(count):
        if source < 0:
            x = _term[op == .compact](inputs[i], upper)
        else:
            comptime if op == .total:
                x = scratch[Int(source) + i]
            else:
                # The last active lane holds the previous group's aggregate.
                var end = min((i + 1) * WARP_SIZE, Int(previous))
                x = scratch[Int(source) + end - 1]
    # All lanes participate. Inputs past the last valid item contribute zero.
    comptime if op == .total:
        var total = warp.sum(x)
        if thread_idx.x == 0:
            if grid_dim.x == 1:
                answer[0] = total
            else:
                scratch[Int(target) + block_idx.x] = total
    else:
        comptime for level in range(5):
            comptime distance = 1 << level
            var earlier = warp.shuffle_up(x, UInt32(distance))
            if thread_idx.x >= distance:
                x += earlier
        if i < Int(count):
            scratch[Int(target) + i] = x
        if grid_dim.x == 1 and thread_idx.x == WARP_SIZE - 1:
            answer[0] = x


def distribute[op: Operation](
    inputs: Values, scratch: Work, packed: Values, prefix: Prefixes,
    upper: Int32, count: Int32, start: Int32,
):
    comptime assert is_gpu() and op != .total
    var i = global_idx.x
    if i < Int(count):
        var at = Int(start) + i
        var value = scratch[at]
        var group = i // WARP_SIZE
        if group > 0:
            # The previous parent contains all earlier groups, in order.
            value += scratch[Int(start) + Int(count) + group - 1]
        if start > 0:
            scratch[at] = value
        else:
            comptime if op == .compact:
                var x = inputs[i]
                if _selected(x, upper):
                    packed[Int(value) - 1] = x
            else:
                prefix[i] = value


def run[op: Operation](ctx: DeviceContext, data: Sample, name: String) raises:
    var n = len(data.values)
    if n == 0:
        assert_equal(data.count, 0)
        assert_equal(data.total, Int64(0))
        return
    var host = ctx.enqueue_create_host_buffer[DType.int32](Capacity)
    var input = ctx.enqueue_create_buffer[DType.int32](Capacity)
    var scratch = ctx.enqueue_create_buffer[DType.int64](Slots)
    var sum_out = ctx.enqueue_create_buffer[DType.int64](1 + Guard)
    var compact_out = ctx.enqueue_create_buffer[DType.int32](Capacity)
    var scan_out = ctx.enqueue_create_buffer[DType.int64](Capacity)
    var src = TileTensor(host, Data)
    for i in range(Capacity):
        src[i] = data.values[i] if i < n else Int32(Sentinel)
    scratch.enqueue_fill(Int64(Sentinel))
    sum_out.enqueue_fill(Int64(Sentinel))
    comptime if op == .compact:
        compact_out.enqueue_fill(Int32(Sentinel))
    elif op == .scan:
        scan_out.enqueue_fill(Int64(Sentinel))
    ctx.synchronize()
    var begin = perf_counter_ns()
    ctx.enqueue_copy(input, host)
    ctx.synchronize()
    var copied = perf_counter_ns()
    var source = -1
    var target = 0
    var previous = 0
    var count = n
    var levels = List[Tuple[Int, Int]]()
    while True:
        var groups = ceildiv(count, WARP_SIZE)
        var used = groups if op == .total else count
        assert_true(target + used <= Slots - Guard)
        ctx.enqueue_function[local_totals[op]](
            TileTensor(input, Data), TileTensor(scratch, Space), TileTensor(sum_out, Result),
            data.upper, Int32(count), Int32(source), Int32(previous), Int32(target),
            grid_dim=groups, block_dim=WARP_SIZE,
        )
        comptime if op != .total:
            if groups > 1 or target == 0:
                levels.append((target, count))
        if groups == 1:
            break
        previous = count
        count = groups
        source = target
        target += used
    comptime if op != .total:
        while len(levels):
            var (start, length) = levels.pop()
            ctx.enqueue_function[distribute[op]](
                TileTensor(input, Data), TileTensor(scratch, Space), TileTensor(compact_out, Data),
                TileTensor(scan_out, Data), data.upper, Int32(length), Int32(start),
                grid_dim=ceildiv(length, 128), block_dim=128,
            )
    ctx.synchronize()
    var end = perf_counter_ns()
    var readable: type_of(end)
    with sum_out.map_to_host() as mapped:
        comptime if op == .compact:
            with compact_out.map_to_host() as compact_host:
                readable = perf_counter_ns()
                var packed = TileTensor(compact_host, Data)
                for i in range(n + Guard):
                    assert_equal(packed[i], data.packed[i])
        elif op == .scan:
            with scan_out.map_to_host() as scan_host:
                readable = perf_counter_ns()
                var prefix = TileTensor(scan_host, Data)
                for i in range(n + Guard):
                    assert_equal(prefix[i], data.prefix[i])
        else:
            readable = perf_counter_ns()
        var answer = TileTensor(mapped, Result)
        var expected = Int64(data.count) if op == .compact else data.total
        assert_equal(answer[0], expected)
        for i in range(1, 1 + Guard):
            assert_equal(answer[i], Int64(Sentinel))
    with scratch.map_to_host() as mapped:
        var work = TileTensor(mapped, Space)
        var written = target if op == .total else target + count
        for i in range(written, written + Guard):
            assert_equal(work[i], Int64(Sentinel))
    if n == Limit:
        print(name, data.upper, data.count, copied - begin, end - copied, readable - end)


def check(ctx: DeviceContext, data: Sample) raises:
    run[.compact](ctx, data, "compact")
    run[.total](ctx, data, "total")
    run[.scan](ctx, data, "scan")


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("the masked experiment requires a GPU")
    print(ctx.device().get_name(), ctx.api())
    for spec in shapes():
        check(ctx, Sample(spec[0], spec[1]))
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
        check(ctx, data)
    print("masked device: ok")
