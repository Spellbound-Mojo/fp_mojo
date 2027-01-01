# error: hides fp.adt.indirect.Owned
"""`Owned[T]` rejects an inline `SumView` field whose own case hides `Owned[T]` inside a `Dict`."""
from fp.adt import Cases, Owned, SumView


struct InnerBadDictSum(SumView, Movable):
    comptime Cases = Cases[Int, Dict[Int, Owned[OuterBadDictSum]]]
    var _value: Self.Cases.Subject

    def __init__(out self, x: Int):
        self._value = Self.Cases.Subject(x)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


@fieldwise_init
struct OuterBadDictSum(Movable):
    var body: InnerBadDictSum


def main():
    var x = Owned(OuterBadDictSum(InnerBadDictSum(1)))
    _ = x^
