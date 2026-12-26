"""Compare Mojo heap traffic in the paired iterator workloads on Linux.

Preload the shared allocation counter and include the storage_soak module.
Resolve the counters before measuring so symbol lookup is outside each sample.
"""

from std.atomic import Atomic, Ordering
from std.testing import assert_equal, assert_true
from bench_algebra import Workload
from bench_fusion import arrays, collect, search, uneven_zip
from bench_remaining import checksum
from storage_soak import allocation_counts


comptime Counter = Pointer[Atomic[Int], MutUntrackedOrigin]


def read(ptr: Counter, index: Int) -> Int:
    return ptr[unsafe_offset=index].load[ordering=Ordering.acquire]()


def measure[run: Workload](ptr: Counter, name: String, n: Int) raises -> Int:
    var before = read(ptr, 0)
    var released = read(ptr, 1)
    var requested = read(ptr, 2)
    var result = run(n, 17)
    var allocations = read(ptr, 0) - before
    var frees = read(ptr, 1) - released
    var size = read(ptr, 2) - requested
    assert_equal(allocations, frees)
    print(name, allocations, frees, size, result)
    return result


def compare[direct: Workload, library: Workload](ptr: Counter, name: String, n: Int) raises:
    var expected = measure[direct](ptr, name + "_direct", n)
    assert_equal(measure[library](ptr, name, n), expected)


def main() raises:
    var address = allocation_counts()
    assert_true(address != 0)
    # alloc_counter.c owns these three atomic words for the whole process.
    var ptr = Counter(unsafe_from_address=address)
    comptime N = 1 << 20
    compare[search[False], search[True]](ptr, "map_find", N)
    compare[uneven_zip[False], uneven_zip[True]](ptr, "filtered_zip_sum", N)
    compare[arrays[False], arrays[True]](ptr, "array_map", N // 128)
    compare[collect[False], collect[True]](ptr, "map_collect", N // 4)
    var expected = measure[checksum[.direct]](ptr, "scan_direct", N)
    assert_equal(measure[checksum[.exact]](ptr, "scan_exact", N), expected)
    assert_equal(measure[checksum[.unknown]](ptr, "scan_unknown", N), expected)
    assert_true(read(ptr, 0) > 0)
