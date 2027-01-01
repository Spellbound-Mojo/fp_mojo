# error: hides fp.adt.indirect.Indirect
"""Custom `InductiveUnion` hiding `Child` inside a `Dict` is rejected at compile time."""
from fp.adt import Cases, InductiveUnion, Indirect, Value, BorrowVisitor, borrowed_visit


@fieldwise_init
struct BadDictLeaf(Movable):
    var n: Int


@fieldwise_init
struct BadDictNode(Movable):
    var table: Dict[Int, Indirect[BadDictExpr]]


struct BadDictExpr(InductiveUnion, Movable):
    comptime Cases = Cases[BadDictLeaf, BadDictNode]
    comptime Child = Indirect[BadDictExpr]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


struct NoopDictVis(BorrowVisitor):
    def __init__(out self):
        pass

    def visit[C: Value](mut self, ref payload: C):
        pass


def main():
    var x: BadDictExpr = BadDictLeaf(1)
    var v = NoopDictVis()
    borrowed_visit(x, v)
