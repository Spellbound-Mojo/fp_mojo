"""Each device position owns one native sequential recurrence."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.memory import ImmPointer
from std.testing import assert_equal, assert_true
from fp.control import fori_loop, while_loop
from _fp_gpu._binding import _TensorBinding, _MappedBinding
from _fp_gpu._materialize import _enqueue_into


def lower_bound[dtype: DType](x: Scalar[dtype]) -> Int:
    return Int(x)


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
    comptime Source = _TensorBinding[dtype, type_of(row_major[n]()), type_of(src).origin]
    for start in [-3, 0, 3, 11]:
        var lower = T(start)
        comptime Mapped = _MappedBinding[
            Source, T, Int, T, lower_bound[dtype], recurrence[dtype, early],
            origin_of(src), origin_of(lower),
        ]
        var args = Mapped.operands(ImmPointer(to=src), ImmPointer(to=lower))
        output.enqueue_fill(T(-1))
        _enqueue_into[Mapped](ctx, args, dst, n)
        ctx.synchronize()
        with output.map_to_host() as mapped:
            var actual = TileTensor(mapped, row_major[n + 1]())
            for i in range(n):
                var bound = T(values[i])
                var reference = T(expected(start, Int(bound), early))
                assert_equal(recurrence[dtype, early](start, bound), reference)
                assert_equal(actual[i], reference)
            assert_equal(actual[n], T(-1))


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("loop mapping requires a GPU")
    assert_true(expected(0, 2, True) != expected(0, 2, False))
    comptime for mode in range(2):
        check[.int16, mode == 1](ctx)
        check[.int32, mode == 1](ctx)
