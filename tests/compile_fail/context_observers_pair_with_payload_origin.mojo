# error: lacking evidence to prove correctness
# error: origin_of(anchor["element"])
# error: origin_of(local["element"])
from fp.functions import pipeline
from fp.callables import BorrowCallable
@fieldwise_init
struct ExpectedObserver[V: Movable & Deinitable](BorrowCallable):
    comptime Payload = Self.V
    comptime Result = Int
    def invoke(self, ref value: Self.V) -> Self.Result: return 1
def check(anchor: List[Int], local: List[Int]):
    var actual = Span(local)
    comptime Actual = type_of(actual)
    comptime Expected = type_of(Span(anchor))
    _ = pipeline(List[Actual]([actual])).pair_with(ExpectedObserver[Expected]()).get()
def main():
    var anchor = List[Int]([1])
    var local = List[Int]([2])
    check(anchor,local)
