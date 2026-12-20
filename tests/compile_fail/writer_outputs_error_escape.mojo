# error: identical(origin_of(owner["element"]), ImmUntrackedOrigin) and identical(origin_of(owner["element"]), ImmUntrackedOrigin)
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.functions import pipeline
from fp.effects import WriterT, Reader, writer, run_log, asks
from fp.algebra import StringMonoid
def fail[o: ImmOrigin](value: Span[Int,o]) raises Span[Int,o] -> Tuple[String,Int]: raise value
def observe(owner: List[Int]) -> type_of(Span(owner)):
    comptime E = type_of(Span(owner))
    comptime R = Reader[E]
    comptime W = WriterT[R,StringMonoid]
    var pointer: def(E) raises E thin -> Tuple[String,Int] = fail[E.origin]
    var pending = run_log[W](writer[W,Int](asks[R](pointer)))
    var view = Span(owner)
    try: _ = pipeline(pending^).run(view)
    except error: return error
    return Span(owner)
def escape() -> Span[Int,ImmUntrackedOrigin]:
    var owner = List[Int]([71])
    return observe(owner)
def main(): _ = escape()
