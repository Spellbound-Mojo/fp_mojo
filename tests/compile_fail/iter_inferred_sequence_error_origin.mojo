# error: cannot implicitly convert
# error: origin_of(other["element"])
from fp.iteration import iterated
from fp.data import Result, Err
def wrong(owner: List[Int], other: List[Int]) -> Result[NoneType,type_of(Span(other))]:
    comptime Failure = type_of(Span(owner))
    return iterated(List[Result[Int,Failure]]([Result[Int,Failure](Err(Span(owner)))])).sequence_void()
def main():
    var owner: List[Int] = [1]
    var other: List[Int] = [2]
    _ = wrong(owner,other)
