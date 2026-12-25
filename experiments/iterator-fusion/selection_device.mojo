"""Explicit T4 traversal for a device-resident selection of Int32 inputs."""

from max.gpu import global_idx, thread_idx, block_idx, grid_dim, WARP_SIZE
from max.gpu.host import DeviceBuffer, DeviceContext
from max.gpu.primitives import warp
from layout import TileTensor, MutTileTensor, row_major
from std.builtin.device_passable import DevicePassable
from std.math import ceildiv
from std.sys.info import is_gpu
from fp.iteration._queries import _check_length, _contribution
from fp.iteration._selection import _SelectionRule
from indexed_pairs import Limit
from masked_inputs import Guard, Operation
from fp.iteration._warp_plan import WarpPlan


# Fixed tensor layouts must describe the full backing allocations. Only
# launches for the current input length use those buffers.
comptime Capacity = Limit + Guard
comptime Plan[op: Operation] = WarpPlan[WARP_SIZE, Limit, op != .total]
# The root of a sum writes only the answer. Guard its unused scratch
# slot as well as the original guard region after that slot.
comptime GuardRows[op: Operation] = Guard + Int(op == .total)
comptime Slots[op: Operation] = Plan[op](Limit).rows + GuardRows[op]
comptime Data = row_major[Capacity]()
comptime Space[op: Operation] = row_major[Slots[op]]()
comptime Result = row_major[1 + Guard]()
comptime Values = MutTileTensor[DType.int32, type_of(Data), MutAnyOrigin]
comptime Work[op: Operation] = MutTileTensor[DType.int64, type_of(Space[op]), MutAnyOrigin]
comptime Final = MutTileTensor[DType.int64, type_of(Result), MutAnyOrigin]
comptime Written[op: Operation] = DType.int32 if op == .compact else DType.int64
comptime Output[op: Operation] = MutTileTensor[Written[op], type_of(Data), MutAnyOrigin]


def local_totals[
    op: Operation, A: DevicePassable & Copyable & Deinitable,
    R: _SelectionRule, bind: def(A) thin -> R,
](
    inputs: Values, scratch: Work[op], answer: Final,
    args: A, count: Int32, source: Int32, previous: Int32, target: Int32,
):
    comptime assert is_gpu() and WARP_SIZE == 32
    var i = global_idx.x
    var x = Int64(0)
    if i < Int(count):
        if source < 0:
            var rule = bind(args)
            var item = rebind[Scalar[R.dtype]](inputs[i])
            x = _contribution[op == .compact](rule, item, rule.matches(item))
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


def distribute[
    op: Operation, A: DevicePassable & Copyable & Deinitable,
    R: _SelectionRule, bind: def(A) thin -> R,
](
    inputs: Values, scratch: Work[op], output: Output[op],
    args: A, count: Int32, start: Int32,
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
            # Mojo 1.3 needs the output element equality restated in
            # each branch of this compile-time choice of tensor type.
            comptime if op == .compact:
                var item = rebind[Scalar[R.dtype]](inputs[i])
                var result = bind(args).selected(item)
                if result:
                    output[Int(value) - 1] = rebind[Scalar[Written[op]]](result.value())
            else:
                output[i] = rebind[Scalar[Written[op]]](value)


struct Workspace[op: Operation](Movable):
    """Own only the buffers required by this operation, outside the launch loop."""
    comptime Vector = DeviceBuffer[Written[Self.op]] if Self.op != .total else type_of(None)
    var scratch: DeviceBuffer[DType.int64]
    var answer: DeviceBuffer[DType.int64]
    var output: Self.Vector

    def __init__(out self, ctx: DeviceContext) raises:
        self.scratch = ctx.enqueue_create_buffer[DType.int64](Slots[Self.op])
        self.answer = ctx.enqueue_create_buffer[DType.int64](1 + Guard)
        comptime if Self.op != .total:
            self.output = ctx.enqueue_create_buffer[Written[Self.op]](Capacity)
        else:
            self.output = None

    @staticmethod
    def plan(n: Int) raises -> Plan[Self.op]:
        if n <= 0 or n > Limit:
            raise Error("device selection requires a nonempty input within capacity")
        comptime if Self.op != .compact:
            _check_length[DType.int32](Int64(n))
        return Plan[Self.op](n)

    def enqueue[
        A: DevicePassable & Copyable & Deinitable,
        R: _SelectionRule, bind: def(A) thin -> R,
    ](
        mut self, ctx: DeviceContext, inputs: Values, args: A, plan: Plan[Self.op],
    ) raises:
        """Queue dependent levels on one stream. The caller owns synchronization."""
        comptime assert R.dtype == DType.int32
        var scratch = TileTensor(self.scratch, Space[Self.op])
        var answer = TileTensor(self.answer, Result)
        for i in range(len(plan)):
            ref level = plan.levels[i]
            ctx.enqueue_function[local_totals[Self.op, A, R, bind]](
                inputs, scratch, answer, args, Int32(level.count), Int32(level.source),
                Int32(level.previous), Int32(level.target),
                grid_dim=level.groups, block_dim=WARP_SIZE,
            )
        comptime if Self.op != .total:
            var output = TileTensor(self.output, Data)
            # The root already holds global prefixes. For a single warp
            # the root is also the leaf and must emit the final output.
            for i in range(max(0, len(plan) - 2), -1, -1):
                ref level = plan.levels[i]
                ctx.enqueue_function[distribute[Self.op, A, R, bind]](
                    inputs, scratch, output, args, Int32(level.count), Int32(level.target),
                    grid_dim=ceildiv(level.count, 128), block_dim=128,
                )
