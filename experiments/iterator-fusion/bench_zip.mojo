"""Compare five ways of consuming the same pairs, from a loop to zip_with.sum."""

from std.builtin.rebind import rebind_var
from std.collections import Array
from std.iter import Iterator, iter
from std.sys import argv
from std.sys.defines import get_defined_int, get_defined_string
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from bench_algebra import median, mix, raw_sample
from bench_fusion import combine, dense, sparse
from fp.iteration import Iter, iterated


comptime Predicate = def(Int) thin -> Bool


def accept(value: Int) -> Bool:
    return True


def half(value: Int) -> Bool:
    return mix(value) >> 27 == 0


enum Route:
    case direct
    case pulls
    case zipped
    case projected
    case summed


enum Filters:
    case both
    case neither
    case left
    case right
    case captured


# Compare the same workloads alone and together. Sharing a concrete native
# zip type across call sites can change inlining of its __next__ method.
comptime CASE = get_defined_string["FP_ZIP_CASE", "all"]()
comptime ONLY = get_defined_int["FP_ZIP_ROUTE", 0]()
comptime PATHS = (Route.direct, Route.pulls, Route.zipped, Route.projected, Route.summed)
comptime COUNT = 5 if ONLY == 0 else 2


@fieldwise_init
struct Inputs:
    var n: Int
    var m: Int
    var seed: Int
    var salt: Int
    var left: List[Int]
    var right: List[Int]


def values(start: Int, size: Int, scrambled: Bool) -> List[Int]:
    var items = List[Int](capacity=size)
    for i in range(start, start + size):
        var x = mix(i) if scrambled else i
        items.append(x ^ (x >> 13) if scrambled else x)
    return items^


@inline(.always)
def consume[path: Route, I: Iterator, J: Iterator](
    var left: Iter[I], var right: Iter[J]
) -> Int where I.Element == Int and J.Element == Int:
    var total = 0
    comptime if path == .pulls:
        # The same left-first pull order, including the last unmatched item.
        try:
            while True:
                var a = rebind_var[Int](left.__next__())
                var b = rebind_var[Int](right.__next__())
                total += combine(a, b)
        except StopIteration:
            return total
    elif path == .zipped:
        for var item in left^.zip(right^):
            var pair = rebind_var[Tuple[Int, Int]](item^)
            total += combine(pair[0], pair[1])
        return total
    elif path == .projected:
        for value in left^.zip_with(right^, combine):
            total += value
        return total
    else:
        return left^.zip_with(right^, combine).sum()


@inline(.always)
def traverse[
    path: Route, lhs: Predicate, rhs: Predicate, filters: Filters,
    I: Iterator, J: Iterator,
](var left: Iter[I], var right: Iter[J], salt: Int) -> Int where I.Element == Int and J.Element == Int:
    comptime if filters == .neither:
        return consume[path](left^, right^)
    elif filters == .left:
        return consume[path](left^.filter[Int](lhs), right^)
    elif filters == .right:
        return consume[path](left^, right^.filter[Int](rhs))
    elif filters == .captured:
        def keep_left(x: Int) {imm salt} -> Bool:
            return lhs(x + salt)
        def keep_right(x: Int) {imm salt} -> Bool:
            return rhs(x + salt)
        return consume[path](left^.filter(keep_left), right^.filter(keep_right))
    else:
        return consume[path](left^.filter[Int](lhs), right^.filter[Int](rhs))


@no_inline
def run[
    path: Route, lhs: Predicate, rhs: Predicate, lists: Bool, filters: Filters,
](data: Inputs) -> Int:
    comptime if path == .direct:
        var salt = data.salt if filters == .captured else 0
        var total = 0
        var j = 0
        for i in range(data.n):
            var a = data.left[i] if lists else data.seed + i
            if not lhs(a + salt):
                continue
            while j < data.m:
                var b = data.right[j] if lists else j
                j += 1
                if rhs(b + salt):
                    total += combine(a, b)
                    break
            else:
                break
        return total
    elif lists:
        return traverse[path, lhs, rhs, filters](
            iterated(iter(data.left)), iterated(iter(data.right)), data.salt
        )
    else:
        return traverse[path, lhs, rhs, filters](
            iterated(range(data.seed, data.seed + data.n)), iterated(range(0, data.m)), data.salt
        )


def compare[
    name: StaticString, lhs: Predicate, rhs: Predicate, filters: Filters = .both, lists: Bool = False,
](n: Int, m: Int, *, scrambled: Bool = False, salt: Int = 0) raises:
    comptime if CASE != "all" and CASE != name:
        return
    # Rotate the first route each sample. Every route reads the same inputs.
    comptime Work = def(Inputs) thin -> Int
    var routes = Array[Work, COUNT](fill=run[.direct, lhs, rhs, lists, filters])
    comptime for i in range(1, COUNT):
        comptime path = PATHS[i if ONLY == 0 else ONLY]
        routes[i] = run[path, lhs, rhs, lists, filters]
    var times = Array[List[Int], COUNT](fill_with=lambda i: List[Int]())
    for sample in range(-1, 10):
        var seed = 17 + max(0, sample)
        var data = Inputs(n, m, seed, salt, List[Int](), List[Int]())
        comptime if lists:
            data.left = values(seed, n, scrambled)
            data.right = values(0, m, scrambled)
        var sums = Array[Int, COUNT](fill=0)
        for position in range(COUNT):
            var index = (position + max(0, sample)) % COUNT
            var start = perf_counter_ns()
            var result = routes[index](data)
            var elapsed = Int(perf_counter_ns() - start)
            sums[index] = result
            if sample >= 0:
                times[index].append(elapsed)
        for i in range(1, COUNT):
            assert_equal(sums[i], sums[0])
        if sample >= 0:
            var labels: Array[String, 5] = ["native", "pulls", "zip", "zip_with", "sum"]
            for position in range(COUNT):
                var index = (position + sample) % COUNT
                var route = index if ONLY == 0 or index == 0 else ONLY
                raw_sample(String(name), sample, labels[route], times[index][sample], sums[index])
    var row = String(name)
    for var samples in times^:
        row += " " + String(median(samples^))
    print(row)


def main() raises:
    comptime assert 0 <= ONLY and ONLY <= 4
    var n = Int(String(argv()[1])) if len(argv()) > 1 else 1 << 20
    var salt = Int(String(argv()[2])) if len(argv()) > 2 else 0
    assert_true(n >= 0)
    comptime if ONLY == 0:
        print("case direct_ns pulls_ns zip_ns zip_with_ns sum_ns")
    else:
        var names: Array[String, 4] = ["pulls_ns", "zip_ns", "zip_with_ns", "sum_ns"]
        print("case direct_ns", names[ONLY - 1])
    compare["plain", accept, accept, .neither](n, n)
    compare["always", accept, accept](n, n)
    compare["left_only", sparse, accept, .left](n, n)
    compare["right_only", accept, sparse, .right](n, n)
    compare["dense_dense", dense, dense](n, n)
    compare["half_half", half, half](n, n)
    compare["sparse_sparse", sparse, sparse](n, n)
    compare["dense_sparse", dense, sparse](n, n)
    compare["sparse_dense", sparse, dense](n, n)
    compare["short_left", dense, sparse](n // 128, n)
    compare["short_right", dense, sparse](n, n // 8)
    compare["captured", dense, sparse, .captured](n, n, salt=salt)
    compare["lists", dense, sparse, lists=True](n, n)
    compare["lists_reversed", sparse, dense, lists=True](n, n)
    compare["scrambled", dense, sparse, lists=True](n, n, scrambled=True)
    compare["lists_captured", dense, sparse, .captured, lists=True](n, n, scrambled=True, salt=salt)
