# error: hides fp.adt.indirect.Owned
"""Custom `InductiveUnion` hiding `Child` inside a `Choice` (nested `SumView`) is rejected at compile time."""
from fp.adt import BorrowVisitor, Cases, Choice, Data, InductiveUnion, Owned, Value, borrowed_visit


@fieldwise_init
struct EmptyCase(Movable):
    var x: Int


@fieldwise_init
struct HiddenHolder(Movable):
    var ch: Owned[SneakyTree]


struct HiddenChoiceData(Data):
    comptime Layer[R: Value] = Cases[EmptyCase, HiddenHolder]


@fieldwise_init
struct SneakyLeaf(Movable):
    var n: Int


@fieldwise_init
struct SneakyBranch(Movable):
    var choice: Choice[HiddenChoiceData]


struct SneakyTree(InductiveUnion, Movable):
    comptime Cases = Cases[SneakyLeaf, SneakyBranch]
    comptime Child = Owned[SneakyTree]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


struct NoopChoiceVis(BorrowVisitor):
    def __init__(out self):
        pass

    def visit[C: Value](mut self, ref payload: C):
        pass


def main():
    var x: SneakyTree = SneakyLeaf(1)
    var v = NoopChoiceVis()
    borrowed_visit(x, v)
