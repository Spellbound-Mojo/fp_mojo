"""One lane per independent frequency query, with identical generated values."""

from std.collections import Array
from fp._internal.loops import _each_index
from fp.iteration._indexed_count import _edge, _unique_count
from fp.iteration._views import _Stride
from max.gpu import global_idx
from max.gpu.host import DeviceContext
from layout import TileTensor, MutTileTensor, row_major
from std.math import ceildiv
from std.sys.info import is_gpu
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from indexed_properties import Queries, Size, cases, clipped_counts, expected, query


comptime Threads = 128
comptime Capacity = Queries + Threads
comptime Layout = row_major[Capacity]()


def frequencies[known: Bool, clipped: Bool](
    output: MutTileTensor[DType.int32, type_of(Layout), MutAnyOrigin],
    n: Int32, width: Int32, queries: Int32,
):
    comptime assert is_gpu() and output.flat_rank == 1
    var i = global_idx.x
    if i < Int(queries):
        output[i] = Int32(query[known, clipped](i, Int(n), Int(width)))


def check_positions(output: MutTileTensor[DType.int32, type_of(Layout), MutAnyOrigin]):
    var i = global_idx.x
    if i < 129:
        var checksum = 0

        def record(index: Int) {mut checksum}:
            checksum = 10 * checksum + index + 1

        _each_index[Never](i % 4, record)
        var evens = _Stride(0, 64, 2)
        var edge = _edge[False](evens, i - 1, False, 0)
        var hits = _unique_count(evens, i - 1)
        output[i] = Int32(checksum + 1000 * edge + 100000 * hits)


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("the properties experiment requires a GPU")
    print(ctx.device().get_name(), ctx.api())
    var storage = ctx.enqueue_create_buffer[DType.int32](Capacity)
    # Isolate the indexed helpers from the timed frequency queries below.
    ctx.enqueue_function[check_positions](
        TileTensor(storage, Layout), grid_dim=ceildiv(129, Threads), block_dim=Threads,
    )
    ctx.synchronize()
    with storage.map_to_host() as mapped:
        var values = TileTensor(mapped, Layout)
        var checksums: Array[Int, 4] = [0, 1, 12, 123]
        for i in range(129):
            # Search even keys 0 through 126, including misses at both ends.
            assert_equal(Int(values[i]), checksums[i % 4] + 1000 * (i // 2) + 100000 * (i % 2))

    var sentinel = Int32(-1)
    for spec in cases():
        var (n, width, queries) = spec
        assert_true(0 <= n <= Size and 1 <= abs(width) <= Size)
        assert_true(n % abs(width) == 0 and 1 <= queries <= Queries)
        if n == 0:
            assert_equal(expected(0, n, width), 0)
            continue
        var counts = clipped_counts(n, width)
        comptime for path in range(4):
            comptime clipped = path >= 2
            storage.enqueue_fill(sentinel)
            ctx.synchronize()
            var begin = perf_counter_ns()
            ctx.enqueue_function[frequencies[path % 2 == 1, clipped]](
                TileTensor(storage, Layout), Int32(n), Int32(width), Int32(queries),
                grid_dim=ceildiv(queries, Threads), block_dim=Threads,
            )
            ctx.synchronize()
            var end = perf_counter_ns()
            with storage.map_to_host() as mapped:
                var ready = perf_counter_ns()
                var result = TileTensor(mapped, Layout)
                for i in range(queries):
                    comptime if clipped:
                        assert_equal(Int(result[i]), counts[i % 7])
                    else:
                        assert_equal(Int(result[i]), expected(i, n, width))
                for i in range(queries, queries + Threads):
                    assert_equal(result[i], sentinel)
                if n == Size and not clipped:
                    print("queries", queries, n, width, path, end - begin, ready - end)
    print("properties device: ok")
