# error: cannot implicitly convert
from fp.effects import IO, Outcome, scoped_io, lift_resource, pure_resource, run_io
def keep[o: ImmOrigin](value: Span[Int,o]) -> IO[Int].Pure[Span[Int,o]]:
    return IO[Int].pure(value)
def run[v: ImmOrigin](view: Span[Int, v]) -> Outcome[Span[Int, v],Int]:
    comptime V = Span[Int, v]
    var pointer: def(V) thin -> IO[Int].Pure[V] = keep[V.origin]
    return run_io(lift_resource(pure_resource[Int](view)).use(scoped_io(pointer)))
def escape() -> Outcome[Span[Int,ImmUntrackedOrigin],Int]:
    var owner = List[Int]([11])
    return run(Span(owner))
def main(): _ = escape()
