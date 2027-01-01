"""Typed errors and pre-order pruning with `FoldHandler` over `Node` (`LayeredInductive`)."""
from std.builtin.rebind import rebind
from std.testing import assert_equal
from fp.adt import Cases, Data, FoldHandler, Node, Value, bottom_up_fold_mut


@fieldwise_init
struct Lit(Copyable):
    var value: Int


@fieldwise_init
struct Div[R: Value](Movable):
    var num: Self.R
    var den: Self.R


@fieldwise_init
struct Mul[R: Value](Movable):
    var left: Self.R
    var right: Self.R


@fieldwise_init
struct Skip[R: Value](Movable):
    """Carries a cached fallback value; when `active` is True, children are pruned."""
    var active: Bool
    var fallback: Int
    var inner: Self.R


struct Calc(Data):
    comptime Layer[R: Value] = Cases[Lit, Div[R], Mul[R], Skip[R]]


comptime Expr = Node[Calc]


@fieldwise_init
struct DivByZero(Copyable, Equatable):
    var numerator: Int


@fieldwise_init
struct SafeEval(FoldHandler):
    comptime Result = Int
    comptime Error = DivByZero
    var pruned: Int
    var folded: Int

    def enter[C: Value](mut self, ref payload: C) raises DivByZero -> Optional[Int]:
        comptime if C == Skip[Expr]:
            ref node = rebind[Skip[Expr]](payload)
            if node.active:
                self.pruned += 1
                return Optional(node.fallback)
        return None

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) raises DivByZero -> Int:
        self.folded += 1
        comptime if C == Lit:
            return rebind[Lit](payload).value
        elif C == Mul[Expr]:
            return children[0] * children[1]
        elif C == Skip[Expr]:
            return children[0]
        else:
            if children[1] == 0:
                raise DivByZero(children[0])
            return children[0] // children[1]


def main() raises:
    var bad = Expr(Div(Expr(Lit(10)), Expr(Lit(0))))

    # Active `Skip` prunes `bad` in `enter`, so division by zero never runs.
    var guarded = Expr(Mul(Expr(Lit(3)), Expr(Skip(True, 14, bad))))
    var h1 = SafeEval(0, 0)
    var ok_value: Int
    try:
        ok_value = bottom_up_fold_mut(guarded, h1)
    except err:
        raise Error("unexpected division by zero: ", err.numerator)
    assert_equal(ok_value, 42)
    assert_equal(h1.pruned, 1)
    assert_equal(h1.folded, 2)

    # Inactive `Skip` descends into `bad` and propagates `DivByZero(10)`.
    var live = Expr(Mul(Expr(Lit(3)), Expr(Skip(False, 14, bad))))
    var h2 = SafeEval(0, 0)
    var failed_num = -1
    try:
        _ = bottom_up_fold_mut(live, h2)
    except err:
        failed_num = err.numerator
    assert_equal(failed_num, 10)

    print("pruned result:", ok_value, "pruned:", h1.pruned, "folded:", h1.folded)
    print("caught numerator:", failed_num)
