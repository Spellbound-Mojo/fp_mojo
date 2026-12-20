# error: cannot implicitly convert
from fp.effects import IO, Outcome, scoped_io, lift_resource, pure_resource, run_io
def fail[o: ImmOrigin](value: Span[Int,o]) raises Span[Int,o] -> IO[Span[Int,o]].Pure[Int]:
    raise value
def run[v: ImmOrigin](view: Span[Int, v]) -> Outcome[Int,Span[Int, v]]:
    comptime E = Span[Int, v]
    var pointer: def(E) raises E thin -> IO[E].Pure[Int] = fail[E.origin]
    return run_io(lift_resource(pure_resource[E](view)).use(scoped_io(pointer)))
def escape() -> Outcome[Int,Span[Int,ImmUntrackedOrigin]]:
    var owner = List[Int]([71])
    return run(Span(owner))
def main(): _ = escape()
