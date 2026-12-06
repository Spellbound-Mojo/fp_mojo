# error: identical(origin_of(owner), ImmUntrackedOrigin) and identical(origin_of(owner), ImmUntrackedOrigin)
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.effects import State, run_value, inspect
def fail[o: ImmOrigin](value: Span[Int,o]) raises Span[Int,o] -> Int: raise value
def observe(owner: List[Int]) -> Span[Int,origin_of(owner)]:
    comptime E = Span[Int,origin_of(owner)]
    var pointer: def(E) raises E thin -> Int = fail[origin_of(owner)]
    try: _ = run_value[State[E]](inspect[State[E]](pointer),Span(owner))
    except error: return error
    return Span(owner)
def escape() -> Span[Int,ImmUntrackedOrigin]:
    var owner = List[Int]([71])
    return observe(owner)
def main(): _ = escape()
