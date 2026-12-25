"""T4 checks for direct and gathered projections and an exact integer sum."""

from max.gpu import global_idx, thread_idx, block_idx, grid_dim, WARP_SIZE
from max.gpu.host import DeviceContext
from max.gpu.primitives import warp
from layout import TileTensor, ImmTileTensor, MutTileTensor, TensorLayout, row_major
from std.math import ceildiv
from std.sys.info import is_gpu
from std.testing import assert_equal
from std.time import perf_counter_ns
from fp.iteration._sources import _IndexedView
from fp.iteration._views import _Reindexed
from indexed_transforms import check_pattern, pattern, picks
from indexed_pairs import window, Limit, cases, check_host, indexed_sum


comptime Threads = 128
comptime MaxWarps = 1024
comptime Values = row_major[Limit + Threads]()
comptime Partials = row_major[MaxWarps]()
comptime Total = row_major[1]()


def project(
    output: MutTileTensor[DType.int64, type_of(Values), MutAnyOrigin],
    left: Int64, right: Int64, count: Int32,
):
    comptime assert is_gpu() and output.flat_rank == 1
    var i = global_idx.x
    if i < Int(count):
        output[i] = Int64(window(Int(left), Int(right), Int(count))[i])


@fieldwise_init
struct DeviceIndices[o: ImmOrigin](_IndexedView):
    comptime Element = Int
    var items: ImmTileTensor[DType.int64, type_of(Values), Self.o]
    var count: Int

    def __len__(self) -> Int:
        return self.count

    def _read(self, index: Int) -> Int:
        return Int(self.items[index])


def gather(
    output: MutTileTensor[DType.int64, type_of(Values), MutAnyOrigin],
    indices: ImmTileTensor[DType.int64, type_of(Values), ImmAnyOrigin],
    left: Int64, right: Int64, count: Int32,
):
    comptime assert is_gpu() and output.flat_rank == 1 and indices.flat_rank == 1
    var i = global_idx.x
    if i < Int(count):
        # check_pattern validated these indices before the copy. The separate
        # device buffer stays read-only until the kernel finishes.
        var source = pattern(window(Int(left), Int(right), Int(count)))
        var view = _Reindexed(source^, DeviceIndices(indices, Int(count)))
        output[i] = Int64(view[i])


def check_output(
    outputs: ImmTileTensor[DType.int64, type_of(Values), ImmAnyOrigin],
    expected: List[Int], sentinel: Int64,
) raises:
    comptime assert outputs.flat_rank == 1
    for i in range(len(expected)):
        assert_equal(Int(outputs[i]), expected[i])
    for i in range(len(expected), len(expected) + Threads):
        assert_equal(outputs[i], sentinel)


def reduce_warps[Input: TensorLayout, Output: TensorLayout](
    values: ImmTileTensor[DType.int64, Input, ImmAnyOrigin],
    partials: MutTileTensor[DType.int64, Output, MutAnyOrigin],
    count: Int32,
):
    comptime assert is_gpu() and values.flat_rank == 1 and partials.flat_rank == 1
    # One full warp per block. Every lane participates, including tail lanes.
    var subtotal = Int64(0)
    var i = global_idx.x
    while i < Int(count):
        subtotal += values[i]
        i += grid_dim.x * WARP_SIZE
    var result = warp.sum(subtotal)
    if thread_idx.x == 0:
        partials[block_idx.x] = result


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("the indexed device check requires a GPU")
    print(ctx.device().get_name(), ctx.api())
    # Keep distinct owners live through both launches and host readback.
    var storage = ctx.enqueue_create_buffer[DType.int64](Limit + Threads)
    var index_storage = ctx.enqueue_create_buffer[DType.int64](Limit + Threads)
    var indices = TileTensor(index_storage, Values)
    var scratch = ctx.enqueue_create_buffer[DType.int64](MaxWarps)
    var result = ctx.enqueue_create_buffer[DType.int64](1)
    var values = TileTensor(storage, Values)
    var partials = TileTensor(scratch, Partials)
    var total = TileTensor(result, Total)
    for data in cases():
        var view = data.view()
        var expected = check_host(data, view)
        var n = len(view)
        var ids = picks(n)
        var transformed = check_pattern(data, expected, ids)
        if n == 0:
            assert_equal(indexed_sum(view), 0)
            continue
        var sentinel = Int64(1 << 50)
        storage.enqueue_fill(sentinel)
        ctx.synchronize()
        var begin = perf_counter_ns()
        ctx.enqueue_function[project](
            values, Int64(view.left.start), Int64(view.right.start), Int32(n),
            grid_dim=ceildiv(n, Threads), block_dim=Threads,
        )
        ctx.synchronize()
        var projected = perf_counter_ns()
        with storage.map_to_host() as mapped:
            var readable = perf_counter_ns()
            var outputs = TileTensor(mapped, Values)
            check_output(outputs.as_imm(), expected, sentinel)
            print("items", n, "project_ns", projected - begin, "map_ns", readable - projected)
        var groups = min(MaxWarps, ceildiv(n, WARP_SIZE))
        ctx.synchronize()
        var start = perf_counter_ns()
        ctx.enqueue_function[reduce_warps[type_of(Values), type_of(Partials)]](
            values.as_imm(), partials, Int32(n), grid_dim=groups, block_dim=WARP_SIZE,
        )
        ctx.enqueue_function[reduce_warps[type_of(Partials), type_of(Total)]](
            partials.as_imm(), total, Int32(groups), grid_dim=1, block_dim=WARP_SIZE,
        )
        ctx.synchronize()
        var reduced = perf_counter_ns()
        with result.map_to_host() as mapped:
            var readable = perf_counter_ns()
            var value = TileTensor(mapped, Total)
            comptime assert value.flat_rank == 1
            assert_equal(Int(value[0]), indexed_sum(view))
            print("sum", value[0], "reduce_ns", reduced - start, "map_ns", readable - reduced)

        storage.enqueue_fill(sentinel)
        ctx.synchronize()
        var prepare = perf_counter_ns()
        with index_storage.map_to_host() as mapped:
            var positions = TileTensor(mapped, Values)
            for i in range(n):
                positions[i] = Int64(ids[i])
        ctx.synchronize()
        var launch = perf_counter_ns()
        ctx.enqueue_function[gather](
            values, indices.as_imm(), Int64(view.left.start), Int64(view.right.start), Int32(n),
            grid_dim=ceildiv(n, Threads), block_dim=Threads,
        )
        ctx.synchronize()
        var done = perf_counter_ns()
        with storage.map_to_host() as mapped:
            var readable = perf_counter_ns()
            var outputs = TileTensor(mapped, Values)
            check_output(outputs.as_imm(), transformed, sentinel)
            print("gather", n, "prepare_ns", launch - prepare, "kernel_ns", done - launch,
                  "map_ns", readable - done)
    print("indexed device: ok")
