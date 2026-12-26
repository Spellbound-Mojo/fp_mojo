"""Paired native and lazy pipelines with the same inputs and work per element."""
from std.collections import Array
from fp.algebra import map, ArrayFamily, ListFamily
from fp.iteration import find, iterated, sum_by
from bench_algebra import mix, Mix, paired_case


def dense(value: Int) -> Bool:
    return mix(value) >> 26 != 0


def sparse(value: Int) -> Bool:
    return mix(value) >> 22 == 0


def selected(var value: Int) -> Optional[Int]:
    return Optional(mix(value)) if dense(value) else None


@no_inline
def mapped_sum(n: Int, seed: Int) -> Int:
    return iterated(range(seed, seed + n)).map(mix).sum()


@no_inline
def projected_sum(n: Int, seed: Int) -> Int:
    return iterated(range(seed, seed + n)).sum_by(mix)


@no_inline
def direct_sum(n: Int, seed: Int) -> Int:
    var total = 0
    for i in range(seed, seed + n):
        total += mix(i)
    return total


@no_inline
def filtered_sum[keep: def(Int) thin -> Bool](n: Int, seed: Int) -> Int:
    return iterated(range(seed, seed + n)).filter(keep).map(mix).sum()


@no_inline
def direct_filter[keep: def(Int) thin -> Bool](n: Int, seed: Int) -> Int:
    var total = 0
    for i in range(seed, seed + n):
        if keep(i):
            total += mix(i)
    return total


def even(value: Int) -> Bool:
    return (value & 1) == 0


@no_inline
def two_filters(n: Int, seed: Int) -> Int:
    return iterated(range(seed, seed + n)).filter(dense).filter(even).map(mix).sum()


def both(value: Int) -> Bool:
    return dense(value) and even(value)


@no_inline
def selected_sum(n: Int, seed: Int) -> Int:
    return iterated(range(seed, seed + n)).filter_map(selected).sum()


def expand(var value: Int) -> type_of(range(0, 0)):
    # Half the inner ranges are empty. The others have one or two values.
    return range(value, value + ((value & 1) * (1 + ((value >> 1) & 1))))


@no_inline
def nested[library: Bool](n: Int, seed: Int) -> Int:
    comptime if library:
        return iterated(range(seed, seed + n)).flat_map(expand).sum()
    else:
        var total = 0
        for i in range(seed, seed + n):
            for j in expand(i):
                total += j
        return total


def combine(var left: Int, var right: Int) -> Int:
    return left ^ right


@no_inline
def uneven_zip[library: Bool](n: Int, seed: Int) -> Int:
    comptime if library:
        var left = iterated(range(seed, seed + n)).filter(dense)
        var right = iterated(range(0, n)).filter(sparse)
        return left^.zip_with(right^, combine).sum()
    else:
        var total = 0
        var right = 0
        for left in range(seed, seed + n):
            if not dense(left):
                continue
            while right < n and not sparse(right):
                right += 1
            if right == n:
                break
            total += combine(left, right)
            right += 1
        return total


def hit(value: Int) -> Bool:
    return (value & 524287) == 0


@no_inline
def search[library: Bool](n: Int, seed: Int) -> Int:
    comptime if library:
        return iterated(range(seed, seed + n)).map(mix).find(hit).or_else(-1)
    else:
        for i in range(seed, seed + n):
            var value = mix(i)
            if hit(value):
                return value
        return -1


@no_inline
def collect[library: Bool](n: Int, seed: Int) -> Int:
    var items: List[Int]
    comptime if library:
        items = iterated(range(seed, seed + n)).map(mix).collect_list()
    else:
        items = List[Int](capacity=n)
        for i in range(seed, seed + n):
            items.append(mix(i))
    var total = 0
    for item in items:
        total += item
    return total


@no_inline
def arrays[library: Bool](n: Int, seed: Int) -> Int:
    comptime Width = 128
    var total = 0
    for batch in range(seed, seed + n):
        var source = Array[Int, Width](fill_with=lambda (i: Int) {batch} -> Int: i + batch)
        var result: Array[Int, Width]
        comptime if library:
            result = map[ArrayFamily[Width]](source^, Mix())
        else:
            result = Array[Int, Width](fill_with=lambda (i: Int) {source} -> Int: mix(source[i]))
        for item in result:
            total += item
    return total


def divisible(value: Int) -> Bool:
    return (value & 63) == 0


@no_inline
def array_terminal[library: Bool, search_first: Bool](n: Int, seed: Int) -> Int:
    comptime Width = 128
    var total = 0
    for batch in range(seed, seed + n):
        var source = Array[Int, Width](fill_with=lambda (i: Int) {batch} -> Int: i + batch)
        comptime if library:
            comptime if search_first:
                total += find(source^, divisible).or_else(-1)
            else:
                total += sum_by(source^, mix)
        else:
            for var item in source^:
                comptime if search_first:
                    if divisible(item):
                        total += item
                        break
                else:
                    total += mix(item)
    return total


@no_inline
def list_map[library: Bool](n: Int, seed: Int) -> Int:
    var source = List[Int](capacity=n)
    for i in range(seed, seed + n):
        source.append(i)
    var result: List[Int]
    comptime if library:
        result = map[ListFamily](source^, Mix())
    else:
        result = List[Int](capacity=n)
        for var item in source^:
            result.append(mix(item))
    var total = 0
    for value in result:
        total += value
    return total


def compare(N: Int) raises:
    paired_case["map_sum", direct_sum, mapped_sum](N)
    paired_case["sum_by", direct_sum, projected_sum](N)
    paired_case["dense_filter_map_sum", direct_filter[dense], filtered_sum[dense]](N)
    paired_case["sparse_filter_map_sum", direct_filter[sparse], filtered_sum[sparse]](N)
    paired_case["two_filters_map_sum", direct_filter[both], two_filters](N)
    paired_case["filter_map_sum", direct_filter[dense], selected_sum](N)
    paired_case["flat_map_sum", nested[False], nested[True]](N)
    paired_case["filtered_zip_sum", uneven_zip[False], uneven_zip[True]](N)
    paired_case["map_find", search[False], search[True]](N)
    paired_case["map_collect", collect[False], collect[True]](N // 4)
    paired_case["array_map", arrays[False], arrays[True]](N // 128)
    paired_case["array_sum_by", array_terminal[False, False], array_terminal[True, False]](N // 128)
    paired_case["array_find", array_terminal[False, True], array_terminal[True, True]](N // 128)
    paired_case["list_map", list_map[False], list_map[True]](N // 4)


def main() raises:
    compare(1 << 20)
