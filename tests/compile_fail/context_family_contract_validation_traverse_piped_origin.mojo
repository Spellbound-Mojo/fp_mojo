# error: lacking evidence to prove correctness
# error: origin_of(anchor["element"])
# error: origin_of(local["element"])
from fp.algebra import ResultFamily, ValidationFamily, ListMonoid, ListFamily, map, map2, map2_lazy, traverse, sequence
from fp.functions import pipeline
from fp.data import Result, Ok, Err

def check(anchor: List[Int], local: List[Int]):
    var actual = Span(local)
    comptime ActualView = type_of(actual)
    comptime ExpectedView = type_of(Span(anchor))
    comptime Actual = List[ActualView]
    comptime Expected = List[ExpectedView]
    comptime Family = ValidationFamily[ListMonoid[ExpectedView]]
    def next(var value: Int) {actual} -> Result[Int, Actual]: return Err(List[ActualView]([actual]))
    _ = pipeline[ListFamily](List[Int]([1])).traverse[Family](next).get()
def main():
    var anchor: List[Int] = [1]
    var local: List[Int] = [2]
    check(anchor, local)
