# error: cannot implicitly convert
from fp.effects import Writer, writer, run
from fp.algebra import ListMonoid
def unwrap(owner: List[Int]) -> Tuple[List[type_of(Span(owner))],Int]:
    comptime L = type_of(Span(owner))
    comptime W = Writer[ListMonoid[L]]
    return run[W](writer[W,Int]((List[L]([Span(owner)]),7)))
def escape() -> Tuple[List[Span[Int,ImmUntrackedOrigin]],Int]:
    var owner = List[Int]([23])
    return unwrap(owner)
def main(): _ = escape()
