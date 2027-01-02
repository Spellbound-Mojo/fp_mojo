"""Each device position owns one native sequential recurrence."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.utils.coord import Coord
from std.collections import Array
from max.algorithm import elementwise
from std.testing import assert_equal, assert_true
from fp._internal.loops import _each_index
from fp.iteration import iterated
from fp.iteration._indexed_count import _edge, _unique_count
from fp.iteration._views import _Stride
from fp.control import fori_loop, while_loop


def recurrence[dtype: DType, early: Bool](
    lower: Int, var bound: Scalar[dtype],
) -> Scalar[dtype]:
    # In this test indices are in [-3, 1025). The carry stays in [0, 1009).
    # The checksum makes reordering or repeating a body step observable.
    comptime T = Scalar[dtype]
    var upper = Int(bound)

    def update(var index: Int, var state: T) -> T:
        return (state * 17 + T(index + 16)) % 1009

    comptime if early:
        comptime Carry = Tuple[Int, T]

        def active(item: Carry) {upper} -> Bool:
            return item[0] < upper and item[1] % 11 != 0

        def advance(var item: Carry) -> Carry:
            return (item[0] + 1, update(item[0], item[1]))

        var result = while_loop(active, advance, (lower, T(1)))
        return result[1]
    else:
        return fori_loop(lower, upper, update, T(1))


def expected(lower: Int, upper: Int, early: Bool) -> Int:
    var state = 1
    for i in range(lower, upper):
        if early and state % 11 == 0:
            break
        state = (state * 17 + i + 16) % 1009
    return state


def check[dtype: DType, early: Bool](ctx: DeviceContext) raises:
    comptime T = Scalar[dtype]
    comptime n = 129
    var host = ctx.enqueue_create_host_buffer[dtype](n)
    var input = ctx.enqueue_create_buffer[dtype](n)
    var output = ctx.enqueue_create_buffer[dtype](n + 1)
    var values = TileTensor(host, row_major[n]())
    for i in range(n):
        values[i] = T(i - 4 if i < n - 1 else 1025)
    ctx.enqueue_copy(input, host)
    var src = TileTensor(input, row_major[n]()).as_imm()
    var dst = TileTensor(output, row_major[n + 1]())
    for start in [-3, 0, 3, 11]:
        def apply[w: Int, alignment: Int = 1](coord: Coord) {var src, var dst, var start}:
            var i = Int(coord[0])
            dst[i] = recurrence[dtype, early](start, src[i])

        output.enqueue_fill(T(-1))
        elementwise[1](apply, Coord(n), ctx)
        ctx.synchronize()
        with output.map_to_host() as mapped:
            var actual = TileTensor(mapped, row_major[n + 1]())
            for i in range(n):
                var bound = T(values[i])
                var reference = T(expected(start, Int(bound), early))
                assert_equal(recurrence[dtype, early](start, bound), reference)
                assert_equal(actual[i], reference)
            assert_equal(actual[n], T(-1))


def twice(var x: Int) -> Int:
    return 2 * x


def subtract(var x: Int, var y: Int) -> Int:
    return x - y


def add(var x: Int, var y: Int) -> Int:
    return x + y


def check_iterators(ctx: DeviceContext) raises:
    comptime n = 129
    var output = ctx.enqueue_create_buffer[DType.int64](n)
    var dst = TileTensor(output, row_major[n]())

    def apply[w: Int, alignment: Int = 1](coord: Coord) {var dst}:
        var i = Int(coord[0])
        var left = iterated(range(6)).map[twice]()
        var differences = left^.zip_with[subtract](range(4))
        var checksum = 0

        def record(index: Int) {mut checksum}:
            checksum = 10 * checksum + index + 1

        _each_index(i % 4, record)
        var evens = _Stride(0, 64, 2)
        var edge = _edge[False](evens, i - 1, False, 0)
        var hits = _unique_count(evens, i - 1)
        var total = differences^.scan_left[add](i).sum()
        dst[i] = Int64(total + checksum + 1000 * edge + 100000 * hits)

    elementwise[1](apply, Coord(n), ctx)
    ctx.synchronize()
    with output.map_to_host() as mapped:
        var actual = TileTensor(mapped, row_major[n]())
        for i in range(n):
            # Differences 0, 1, 2, 3 yield offsets 0, 0, 1, 3, 6.
            var checksum: Array[Int, 4] = [0, 1, 12, 123]
            # Search even keys 0 through 126, including misses at both ends.
            var expected = 5 * i + 10 + checksum[i % 4]
            assert_equal(actual[i], Int64(expected + 1000 * (i // 2) + 100000 * (i % 2)))


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("loop mapping requires a GPU")
    check_iterators(ctx)
    assert_true(expected(0, 2, True) != expected(0, 2, False))
    comptime for mode in range(2):
        check[.int16, mode == 1](ctx)
        check[.int32, mode == 1](ctx)
