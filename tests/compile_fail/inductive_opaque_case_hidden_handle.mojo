# error: hides fp.adt.indirect.Owned
"""`SumView` with an opaque container case (`Dict[Int, Owned[Self]]`) hiding handles is rejected at compile time."""
from fp.adt import Cases, Owned, SumView, Value


struct OpaqueBadSum(SumView, Movable):
    comptime Cases = Cases[Int, Dict[Int, Owned[OpaqueBadSum]]]
    var _value: Self.Cases.Subject

    def __init__(out self, x: Int):
        self._value = Self.Cases.Subject(x)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


def main():
    var x = Owned(OpaqueBadSum(1))
    _ = x^
