"""Check fixed-size local computations on independently readable array elements."""

from std.collections import Array
from std.testing import assert_equal
from fp.algebra import (
    IdentityFamily, IorFamily, IorValidationFamily, ResultFamily, SIMDSumMonoid,
    flat_map, get_or_else_effect, map, map2, pure, traverse,
)
from fp.arrays import Dense, Expression, indexed, run as evaluate
from fp.callables import Unary, Binary, BorrowCallable, Thunk
from fp.data import Both, Ior, Left, Result, Right
from fp.effects import (
    LiftAsk, LiftProject, LiftStateful, LiftTell, OptionalT, Reader, ReaderT, ResultT,
    State, Writer, ask, asks, get, lift, modify, run, run_log, tell, writer,
)
from fp.functions import pipeline
from fp.iteration import traverse_void
from test_expression_host import Fields


@fieldwise_init
struct Shift(Unary, BorrowCallable, Copyable):
    comptime Arg = Int32
    comptime Out = Int32
    comptime Payload = Int32
    comptime Result = Int32
    var delta: Int32

    def call(self, var x: Int32) -> Int32:
        return x + self.delta

    def invoke(self, ref x: Int32) -> Int32:
        return self.call(x)


@fieldwise_init
struct Difference(Binary):
    comptime First = Int32
    comptime Second = Int32
    comptime Out = Int32

    def call(self, var a: Int32, var b: Int32) -> Int32:
        return a - b


comptime R = Reader[Int32]
comptime S = State[Int32]
comptime Sum = SIMDSumMonoid[.int32, 1]
comptime W = Writer[Sum]
comptime Pair = Tuple[Int32, Int32]
comptime Checked = Result[Int32, Int32]
comptime Report = Ior[Int32, Int32]
comptime fields = 16


@fieldwise_init
struct Weigh(Unary):
    comptime Arg = Tuple[Int32, Int32, Int32]
    comptime Out = Int32

    def call(self, var args: Self.Arg) -> Int32:
        return 100 * args[0] + 10 * args[1] + args[2]


def checked(x: Int32, code: Int32) -> Checked:
    if x < 0:
        return ResultFamily[Int32].fail[Int32](code)
    return lift[ResultT[IdentityFamily, Int32]](x)


def result_score(var result: Checked) -> Int32:
    try:
        return pipeline(result^).raise_on_err()
    except error:
        return -error


def score(report: Report) -> Int32:
    if report.isa[Left[Int32]]():
        return -report[Left[Int32]].value
    if report.isa[Both[Int32, Int32]]():
        ref pair = report[Both[Int32, Int32]]
        return pair.left + pair.right
    return Int32.min


@fieldwise_init
struct Missing(Thunk):
    comptime Out = Int32
    def call(self) -> Int32:
        return Int32.min


@fieldwise_init
struct Visit(Unary):
    comptime Arg = Int32
    comptime Out = W.Pure[Optional[Int32]]

    def call(self, var x: Int32) -> Self.Out:
        var item = Optional(x) if x >= 0 else Optional[Int32]()
        return writer[W, Optional[Int32]]((Int32(1), item))


@fieldwise_init
struct Local(Unary, Fields):
    """The only captured field is a scalar. Each lane creates its own values."""
    comptime Arg = Int32
    comptime Out = Tuple[Pair, Pair, Pair, Pair, Pair, Pair, Pair, Pair]
    var delta: Int32

    def call(self, var x: Int32) -> Self.Out:
        comptime RS = ReaderT[S, Int32]
        comptime RW = ReaderT[W, Int32]
        comptime StateOps = LiftStateful[RS, S]
        var env = run[R](ask[LiftAsk[OptionalT[R], R]](), x)
        var value = run[R](map[R](ask[R](), Shift(self.delta)), env.unsafe_value()) if env else Int32(-1024)
        var initial = run[S](run[RS](get[StateOps](), value), x)
        var state = run[S](run[RS](modify[StateOps](Shift(value)), x), initial[1])
        var mark = run_log[W](run[RW](tell[LiftTell[RW, W]](initial[0] * 2), x))
        var left = writer[W, Int32]((mark, x * 3))
        var total = traverse[IdentityFamily, IdentityFamily](value, Shift(x))
        var right = writer[W, Int32]((value, total))
        var logged = run[W](map2[W](Difference(), left^, right^))

        var shifted = flat_map[IdentityFamily](pure[IdentityFamily](x), Shift(self.delta))
        var projection = asks[LiftProject[OptionalT[R], R]](Shift(self.delta))
        var middle = run[R](projection^, x) if shifted >= 0 else Optional[Int32]()
        var mapped = pipeline(lift[OptionalT[IdentityFamily]](x)).map_n((middle, Optional(self.delta)), Weigh()).get_or_else(Missing())
        var product = pipeline(Optional(x)).product_n((middle, Optional(self.delta))).to_result(Missing()).get()
        var present = (mapped, product._ok().value[1] if product.is_ok() else product._err().value)

        # Two simultaneous failures distinguish fail-fast and accumulating families.
        var first = pipeline(checked(x, 1)).map_n((pure[ResultFamily[Int32]](value), checked(self.delta, 4)), Weigh()).get()
        var all_errors = pipeline(checked(x, 1)).accumulate_errors[Sum]().map_n(
            (pure[ResultFamily[Int32]](value), checked(self.delta, 4)), Weigh()
        ).get()

        # Log 1 belongs to the left effect, log 2 only to a selected right.
        var maybe = run[W](map2[OptionalT[W]](
            Difference(),
            writer[W, Optional[Int32]]((Int32(1), middle)),
            lift[OptionalT[W]](writer[W, Int32]((Int32(2), self.delta))),
        ))
        var (out_log, outcome) = run[W](map2[ResultT[W, Int32]](
            Difference(),
            writer[W, Checked]((Int32(1), checked(x, 1))),
            writer[W, Checked]((Int32(2), checked(self.delta, 4))),
        ))
        var steps: Array[Int32, 3] = [x, value, self.delta]
        var visits = run[W](traverse_void[OptionalT[W]](steps^, Visit()))

        # The left always carries a diagnostic. A right failure adds four
        # only if the family actually evaluates that side.
        var note = Report(Left(Int32(1))) if x < 0 else Report(Both(Int32(1), x))
        var next = Report(Left(Int32(4))) if self.delta < 0 else Report(Right(self.delta))
        var moved = map[IorFamily[Sum]](note^, Shift(self.delta))
        var one = map2[IorFamily[Sum]](Difference(), moved.copy(), next.copy())
        var both = map2[IorValidationFamily[Sum]](Difference(), moved^, next^)
        return ((value, state[1]), logged^, present, (
            result_score(first^),
            result_score(all_errors^),
        ), (maybe[0], get_or_else_effect[IdentityFamily](Missing(), maybe[1])),
            (out_log, result_score(outcome^)),
            (visits[0], Int32(1) if visits[1] else Int32(0)), (score(one), score(both)))


comptime n = 131


def inputs() -> List[Int32]:
    var xs = List[Int32]()
    for i in range(n):
        xs.append(Int32(i % 33 - 16))
    return xs^


def reference(xs: List[Int32], delta: Int32) raises -> List[Local.Out]:
    var cpu = List[Local.Out](length=n, fill=Local.Out())
    evaluate(Expression(indexed(xs)).map(Local(delta)), Dense(), cpu)
    for i in range(n):
        var x = xs[i]
        var value = x + delta
        var weight = 100 * x + 10 * value + delta
        var errors = (1 if x < 0 else 0) + (4 if delta < 0 else 0)
        var expected = (
            (value, 2 * x + delta), (3 * x + delta, x - delta),
            (weight, value) if value >= 0 else (Int32.min, Int32.min),
            (Int32(-1) if x < 0 else Int32(-4) if delta < 0 else weight,
             -Int32(errors) if errors else weight),
            (Int32(3), x) if value >= 0 else (Int32(1), Int32.min),
            (Int32(1) if x < 0 else Int32(3),
             Int32(-1) if x < 0 else Int32(-4) if delta < 0 else x - delta),
            (Int32(1) if x < 0 else Int32(2) if value < 0 else Int32(3),
             Int32(1) if x >= 0 and value >= 0 and delta >= 0 else Int32(0)),
            (Int32(-1) if x < 0 else Int32(-5) if delta < 0 else x + 1,
             Int32(-5) if delta < 0 else Int32(-1) if x < 0 else x + 1),
        )
        comptime for j in range(fields):
            assert_equal(cpu[i][j//2][j%2], expected[j//2][j%2])
    return cpu^


def main() raises:
    var xs = inputs()
    for delta in [Int32(-4), 0, 3]:
        _ = reference(xs, delta)
