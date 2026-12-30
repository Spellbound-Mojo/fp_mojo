"""Paired device materialization experiment. Optional arguments set size and rounds."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceBuffer, DeviceContext
from std.builtin.rebind import rebind_var
from std.memory import ImmPointer
from std.sys import argv
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from _fp_gpu._binding import _DeviceBinding, _MappedBinding, _TensorBinding
from _fp_gpu._materialize import _enqueue_into
from _fp_gpu._indexed_reduction import _ReductionSchedule, _enqueue_reduction
from _fp_gpu._reduction import _SumCodec
from support.codecs import _ProductCodec
from _fp_gpu.selection import Workspace
from test_loop_mapping import recurrence, expected, lower_bound
from test_selection_workspace import Rule, qualify


# Every projected value is in [0, 1009). Even a million squares fit Int64.
comptime Moments = _ProductCodec[_SumCodec, _SumCodec]


def increment(start: Int, var value: Int32) -> Int32:
    return value + Int32(start)


def moments[T: Movable & Deinitable](scale: Int, var value: T) -> Tuple[Int64, Int64]:
    comptime assert T == Int32
    var x = Int64(rebind_var[Int32](value^))
    return (x, Int64(scale) * x * x)


def consume[B: _DeviceBinding](
    ctx: DeviceContext, args: B.Args, n: Int, workload: Int,
    scratch: DeviceBuffer[.int64], result: DeviceBuffer[.int64],
    mut compact: Workspace[.compact, .int32], mut total: Workspace[.total, .int32],
) raises:
    comptime assert B.View.Element == Int32
    comptime R = Rule[.int32]
    if workload == 0 or workload == 3:
        var scale = Int32(1)
        comptime P = _MappedBinding[
            B, Int32, Int, Moments.Execution.Algebra.Value, lower_bound[.int32], moments[B.View.Element],
            origin_of(args), origin_of(scale),
        ]
        var bound = P.operands(ImmPointer(to=args), ImmPointer(to=scale))
        _enqueue_reduction[Moments, P](ctx, bound, scratch, result, n)
    if workload == 1:
        compact._enqueue_bound[B, Int32, R, qualify[.int32]](ctx, args, Int32(32), n)
    if workload >= 2:
        total._enqueue_bound[B, Int32, R, qualify[.int32]](ctx, args, Int32(500), n)


def submit[
    project: def(Int, var Int32) thin -> Int32,
](
    ctx: DeviceContext, input: DeviceBuffer[.int32], mut temp: DeviceBuffer[.int32],
    n: Int, workload: Int, staged: Bool,
    scratch: DeviceBuffer[.int64], result: DeviceBuffer[.int64],
    mut compact: Workspace[.compact, .int32], mut total: Workspace[.total, .int32],
) raises:
    var layout = row_major(n)
    var tensor = TileTensor(input, layout).as_imm()
    var start = Int32(1)
    comptime Source = _TensorBinding[.int32, type_of(layout), type_of(tensor).origin]
    comptime Map = _MappedBinding[
        Source, Int32, Int, Int32, lower_bound[.int32], project,
        origin_of(tensor), origin_of(start),
    ]
    var args = Map.operands(ImmPointer(to=tensor), ImmPointer(to=start))
    if staged:
        _enqueue_into[Map](ctx, args, TileTensor(temp, layout), n)
        var data = TileTensor(temp, layout).as_imm()
        comptime Stored = _TensorBinding[.int32, type_of(layout), type_of(data).origin]
        consume[Stored](ctx, data, n, workload, scratch, result, compact, total)
    else:
        consume[Map](ctx, args, n, workload, scratch, result, compact, total)


def main() raises:
    var n = Int(String(argv()[1])) if len(argv()) > 1 else 129
    var rounds = Int(String(argv()[2])) if len(argv()) > 2 else 2
    assert_true(0 < n <= 1 << 20 and 0 < rounds <= 100)
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("device fusion comparison requires a GPU")
    var host = ctx.enqueue_create_host_buffer[.int32](n)
    var input = ctx.enqueue_create_buffer[.int32](n)
    var temp = ctx.enqueue_create_buffer[.int32](n)
    var rows = max(1, _ReductionSchedule(n).rows * Moments.Size)
    var scratch = ctx.enqueue_create_buffer[.int64](rows)
    var result = ctx.enqueue_create_buffer[.int64](Moments.Size)
    var compact = Workspace[.compact, .int32].allocate(ctx, n)
    var total = Workspace[.total, .int32].allocate(ctx, n)
    var values = TileTensor(host, row_major(n))
    var packed = List[Int32]()
    var sum = Int64(0)
    var squares = Int64(0)
    var selected = Int64(0)
    var recur = Int64(0)
    var recur2 = Int64(0)
    for i in range(n):
        var x = (i * 37) % 64
        values[i] = Int32(x)
        sum += Int64(x + 1)
        squares += Int64((x + 1) * (x + 1))
        if x + 1 >= 32:
            packed.append(Int32(x + 1))
        var y = Int64(expected(1, x, False))
        recur += y
        recur2 += y * y
        if y >= 500:
            selected += y
    ctx.synchronize()
    print("slots", n, rows, len(compact.scratch), len(total.scratch))
    var seed = 379
    for r in range(rounds + 1):
        for j in range(4):
            var op = (j + r) % 4
            seed = (seed * 48271) % 2147483647
            for trial in range(2):
                var staged = (seed + trial) % 2 == 1
                var begin = perf_counter_ns()
                ctx.enqueue_copy(input, host)
                ctx.synchronize()
                var ready = perf_counter_ns()
                if op < 2:
                    submit[increment](ctx, input, temp, n, op, staged, scratch, result, compact, total)
                else:
                    submit[recurrence[.int32, False]](
                        ctx, input, temp, n, op, staged, scratch, result, compact, total,
                    )
                var submitted = perf_counter_ns()
                ctx.synchronize()
                var done = perf_counter_ns()
                var readable = done
                if op == 0 or op == 3:
                    with result.map_to_host() as data:
                        var pair = TileTensor(data, row_major[2]())
                        readable = perf_counter_ns()
                        assert_equal(pair[0], sum if op == 0 else recur)
                        assert_equal(pair[1], squares if op == 0 else recur2)
                if op >= 2:
                    with total.answer.map_to_host() as data:
                        var answer = TileTensor(data, row_major[1]())
                        readable = perf_counter_ns()
                        assert_equal(answer[0], selected)
                if op == 1:
                    with compact.answer.map_to_host() as data:
                        assert_equal(TileTensor(data, row_major[1]())[0], Int64(len(packed)))
                    with rebind[DeviceBuffer[.int32]](compact.output).map_to_host() as data:
                        var items = TileTensor(data, row_major(n))
                        readable = perf_counter_ns()
                        for i in range(len(packed)):
                            assert_equal(items[i], packed[i])
                print("sample", r, op, Int(staged), ready - begin, submitted - ready,
                      done - ready, readable - done, readable - begin)
