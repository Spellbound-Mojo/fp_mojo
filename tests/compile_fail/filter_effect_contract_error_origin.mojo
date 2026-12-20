# error: cannot implicitly convert
# error: origin_of(other["element"])
from algebra_support.filter_effect_contracts import filtered
from fp.algebra import ListFamily, OptionalFamily, ResultFamily
from fp.callables import BorrowSignature
from fp.data import Result,Err
def wrong(owner: List[Int], other: List[Int]) -> Result[List[Int],type_of(Span(other))]:
    var view = Span(owner)
    comptime Failure = type_of(view)
    def fail(value: Int) {view} -> Result[Bool,Failure]: return Err(view)
    return filtered[ListFamily,ResultFamily[Failure]](range(2),BorrowSignature[Int,Result[Bool,Failure]].capture(fail))
def main():
    var owner: List[Int] = [1]
    var other: List[Int] = [2]
    _ = wrong(owner,other)
