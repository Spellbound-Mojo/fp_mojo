# error: identical(origin_of(owner["element"]), ImmUntrackedOrigin) and identical(origin_of(owner["element"]), ImmUntrackedOrigin)
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.effects import Writer, run_value
from fp.algebra import StringMonoid
def select(owner: List[Int]) -> type_of(Span(owner)):
    comptime W = Writer[StringMonoid]
    return run_value[W](W.pure(Span(owner)))
def escape() -> Span[Int,ImmUntrackedOrigin]:
    var owner = List[Int]([11])
    return select(owner)
def main(): _ = escape()
