# error: cannot implicitly convert
# error: origin_of(other["element"])
from fp.iteration import iterated
from fp.callables import BorrowSignature
from fp.data import Result,Err
def wrong(owner: List[Int], other: List[Int]) -> Result[List[Int],type_of(Span(other))]:
    var view = Span(owner)
    comptime Failure = type_of(view)
    def fail(value: Int) {view} -> Result[Int,Failure]: return Err(view)
    return iterated(range(2)).traverse_tap(BorrowSignature[Int,Result[Int,Failure]].capture(fail))
def main():
    var owner: List[Int] = [1]
    var other: List[Int] = [2]
    _ = wrong(owner,other)
