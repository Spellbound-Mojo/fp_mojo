# error: identical(origin_of(owner["element"]), ImmUntrackedOrigin) and identical(origin_of(owner["element"]), ImmUntrackedOrigin)
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.effects import Reader, asks, run
def read[o: ImmOrigin](value: Span[Int,o]) -> Span[Int,o]: return value
def project[v: ImmOrigin](view: Span[Int, v]) -> Span[Int, v]:
    comptime V = Span[Int, v]
    var pointer: def(V) thin -> V = read[V.origin]
    return run[Reader[V]](asks[Reader[V]](pointer),view)
def escape() -> Span[Int,ImmUntrackedOrigin]:
    var owner = List[Int]([11])
    return project(Span(owner))
def main(): _ = escape()
