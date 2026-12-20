# error: cannot implicitly convert
# error: origin_of(other["element"])
from fp.iteration import iterated
from fp.data import Result, Err
def wrong[v: ImmOrigin](view: Span[Int, v], other: List[Int]) -> Result[NoneType, type_of(Span(other))]:
    comptime Failure = type_of(view)
    def fail(var error: Failure) -> Result[Int, Failure]: return Err(error)
    var pointer: def(var Failure) thin -> Result[Int, Failure] = fail
    return iterated(List[Failure]([view])).traverse_void(pointer)
def main():
    var owner: List[Int] = [1]
    var other: List[Int] = [2]
    _ = wrong(Span(owner), other)
