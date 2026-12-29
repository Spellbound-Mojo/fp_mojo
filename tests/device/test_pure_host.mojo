"""Check fixed-size local computations on independently readable array elements."""

from std.testing import assert_equal
from fp.algebra import SIMDSumMonoid, map, map2
from fp.arrays import Dense, Expression, indexed, run as evaluate
from fp.callables import Unary, Binary
from fp.effects import Reader, State, Writer, ask, modify, run, run_writer, writer
from test_expression_host import Fields


@fieldwise_init
struct Shift(Unary, Copyable):
    comptime Arg = Int32
    comptime Out = Int32
    var delta: Int32

    def call(self, var x: Int32) -> Int32:
        return x + self.delta


@fieldwise_init
struct Difference(Binary):
    comptime First = Int32
    comptime Second = Int32
    comptime Out = Int32

    def call(self, var a: Int32, var b: Int32) -> Int32:
        return a - b


comptime R = Reader[Int32]
comptime S = State[Int32]
comptime W = Writer[SIMDSumMonoid[.int32, 1]]
comptime Pair = Tuple[Int32, Int32]


@fieldwise_init
struct Local(Unary, Fields):
    """The only captured field is a scalar. Each lane creates its own values."""
    comptime Arg = Int32
    comptime Out = Tuple[Pair, Pair]
    var delta: Int32

    def call(self, var x: Int32) -> Self.Out:
        var value = run[R](map[R](ask[R](), Shift(self.delta)), x)
        var state = run[S](modify[S](Shift(value)), x)
        var left = writer[W, Int32]((x * 2, x * 3))
        var right = writer[W, Int32]((value, state[1]))
        var logged = run_writer[W](map2[W](Difference(), left^, right^))
        return ((value, state[1]), logged^)


comptime n = 131


def inputs() -> List[Int32]:
    var xs = List[Int32]()
    for i in range(n):
        xs.append(Int32(i % 33 - 16))
    return xs^


def reference(xs: List[Int32], delta: Int32) raises -> List[Local.Out]:
    var zero = (Int32(0), Int32(0))
    var cpu = List[Local.Out](length=n, fill=(zero, zero))
    evaluate(Expression(indexed(Span(xs))).map(Local(delta)), Dense(), cpu)
    for i in range(n):
        var x = xs[i]
        var expected = ((x + delta, 2 * x + delta), (3 * x + delta, x - delta))
        comptime for j in range(4):
            assert_equal(cpu[i][j//2][j%2], expected[j//2][j%2])
    return cpu^


def main() raises:
    var xs = inputs()
    for delta in [Int32(-4), 0, 3]:
        _ = reference(xs, delta)
