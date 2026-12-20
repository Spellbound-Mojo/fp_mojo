# error: identical(origin_of(local["element"]), ImmUntrackedOrigin) and identical(origin_of(local["element"]), ImmUntrackedOrigin)
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.algebra import Monoid
from fp.effects import Writer, writer
from fp.functions import pipeline
struct Log[o: ImmOrigin](Monoid):
    comptime Value = Optional[Span[Int,Self.o]]
    @staticmethod
    def empty() -> Self.Value: return None
    @staticmethod
    def combine(var left: Self.Value, var right: Self.Value) -> Self.Value: return right^
def appended[o: ImmOrigin](ref[o] owner: List[Int]) -> type_of(Span(owner)):
    comptime W = Writer[Log[type_of(Span(owner)).origin]]
    var result = pipeline(writer[W,Int]((Optional[type_of(Span(owner))](),7))).tell(Optional(Span(owner))).run()
    return result[0].value()
def bad() -> Span[Int,ImmUntrackedOrigin]:
    var local = List[Int]([1])
    return appended(local)
def main():
    _ = bad()
