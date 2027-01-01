# error: hides fp.adt.indirect.Owned
"""Custom `InductiveUnion` hiding `Child` inside a wrapper struct is rejected at compile time."""
from fp.adt import Cases, InductiveUnion, Owned, Value, BorrowVisitor, borrowed_visit


@fieldwise_init
struct HiddenWrap(Movable):
    var span: Int
    var child: Owned[BadWrapExpr]


@fieldwise_init
struct BadWrapLeaf(Movable):
    var n: Int


@fieldwise_init
struct BadWrapNode(Movable):
    var wrapped: HiddenWrap


struct BadWrapExpr(InductiveUnion, Movable):
    comptime Cases = Cases[BadWrapLeaf, BadWrapNode]
    comptime Child = Owned[BadWrapExpr]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


struct NoopVis(BorrowVisitor):
    def __init__(out self):
        pass

    def visit[C: Value](mut self, ref payload: C):
        pass


def main():
    var x: BadWrapExpr = BadWrapLeaf(1)
    var v = NoopVis()
    borrowed_visit(x, v)
