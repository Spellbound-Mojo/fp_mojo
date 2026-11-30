# error: Cases.project: owner stores more than one inline Cases.Subject field
"""`Cases.project` rejects structs storing more than one inline `Cases.Subject` field."""
from fp.adt import Cases, SumView, Value


@fieldwise_init
struct AmbA(Copyable):
    var x: Int


@fieldwise_init
struct AmbB(Copyable):
    var y: Int


struct AmbiguousSum(SumView, Movable):
    comptime Cases = Cases[AmbA, AmbB]
    var _first: Self.Cases.Subject
    var _second: Self.Cases.Subject

    def __init__(out self, var a: AmbA, var b: AmbB):
        self._first = Self.Cases.Subject(a^)
        self._second = Self.Cases.Subject(b^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._first)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


def main():
    var s = AmbiguousSum(AmbA(1), AmbB(2))
    _ = s.get[0]().x
