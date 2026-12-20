# error: cannot implicitly convert
# error: origin_of(other["element"])
from fp.iteration import iterated
from fp.callables import BorrowSignature
def wrong(owner: List[Int], other: List[Int]) -> Optional[List[type_of(Span(other))]]:
    comptime View = type_of(Span(owner))
    def inspect(value: View) -> Optional[Int]: return Optional(len(value))
    return iterated(List[View]([Span(owner)])).traverse_tap(BorrowSignature[View,Optional[Int]].capture(inspect))
def main():
    var owner: List[Int] = [1]
    var other: List[Int] = [2]
    _ = wrong(owner,other)
