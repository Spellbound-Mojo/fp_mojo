"""Adjacent values and sparse consecutive reductions in one native T4 launch."""

from max.gpu import global_idx
from max.gpu.host import DeviceContext
from layout import TileTensor, MutTileTensor, row_major
from std.math import ceildiv
from std.sys.info import is_gpu
from std.testing import assert_equal
from std.time import perf_counter_ns
from indexed_pairs import Limit
from indexed_segments import Edges, Heads, Keys, check, edge, expected, inputs, records


comptime Threads = 128
comptime Fields = 4
comptime Rows = Limit + Threads
comptime Layout = row_major[Fields * Rows]()


def project(
    output: MutTileTensor[DType.int32, type_of(Layout), MutAnyOrigin],
    start: Int32, count: Int32, width: Int32,
):
    comptime assert is_gpu() and output.flat_rank == 1
    var i = global_idx.x
    if i < Int(count):
        var keys = Keys(Int(start), Int(count), Int(width))
        var edges = Edges(keys.copy())
        var heads = Heads(records(keys))
        # Four disjoint planes. Zero count means no run starts in this lane.
        # Bounds checked on the host give |sum| <= 17 * Limit, which fits Int32.
        output[i] = Int32(edges[i]) if i < len(edges) else 0
        var head = heads[i]
        var key = 0
        var total = 0
        var length = 0
        if head:
            var record = head.unsafe_take()
            key = record[0]
            total = record[1][0]
            length = record[1][1]
        output[Rows + i] = Int32(key)
        output[2 * Rows + i] = Int32(total)
        output[3 * Rows + i] = Int32(length)


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("the segment experiment requires a GPU")
    print(ctx.device().get_name(), ctx.api())
    var storage = ctx.enqueue_create_buffer[DType.int32](Fields * Rows)
    var output = TileTensor(storage, Layout)
    var sentinel = Int32(1 << 30)
    for keys in inputs():
        check(keys)
        var n = len(keys)
        if n == 0:
            continue
        storage.enqueue_fill(sentinel)
        ctx.synchronize()
        var begin = perf_counter_ns()
        ctx.enqueue_function[project](
            output, Int32(keys.start), Int32(n), Int32(keys.width),
            grid_dim=ceildiv(n, Threads), block_dim=Threads,
        )
        ctx.synchronize()
        var end = perf_counter_ns()
        with storage.map_to_host() as mapped:
            var readable = perf_counter_ns()
            var result = TileTensor(mapped, Layout)
            var groups = 0
            for i in range(n):
                var pair = edge(keys[i], keys[i + 1]) if i + 1 < n else 0
                assert_equal(Int(result[i]), pair)
                var want = expected(keys, i)
                if want:
                    var hit = want.unsafe_take()
                    groups += 1
                    assert_equal(Int(result[Rows + i]), hit[0])
                    assert_equal(Int(result[2 * Rows + i]), hit[1][0])
                    assert_equal(Int(result[3 * Rows + i]), hit[1][1])
                else:
                    for plane in range(1, Fields):
                        assert_equal(result[plane * Rows + i], Int32(0))
            for plane in range(Fields):
                for i in range(n, n + Threads):
                    assert_equal(result[plane * Rows + i], sentinel)
            print("items", n, "width", keys.width, "groups", groups,
                  "kernel_ns", end - begin, "map_ns", readable - end)
    print("segments device: ok")
