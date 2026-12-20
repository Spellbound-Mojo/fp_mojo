# error: identical(origin_of(owner["element"]), ImmUntrackedOrigin) and identical(origin_of(owner["element"]), ImmUntrackedOrigin)
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.functions import pipeline
from fp.effects import State
def select(owner: List[Int]) -> type_of(Span(owner)):
    comptime I = State[type_of(Span(owner))]
    return pipeline(I.pure(7)).run_state(Span(owner))
def escape() -> Span[Int,ImmUntrackedOrigin]:
    var owner = List[Int]([11])
    return select(owner)
def main(): _ = escape()
