# error: constraint
from fp.data import Ior, Both
from fp.algebra import map, IorFamily, ListMonoid
from fp.functions import Identity
def check(left: List[Int], right: List[Int]):
    comptime E = List[type_of(Span(left))]
    comptime Other = List[type_of(Span(right))]
    var issues = Other([Span(right)])
    _ = map[IorFamily[ListMonoid[type_of(Span(left))]]](Ior[Other, Int](Both(issues^, 1)), Identity[Int]())
def main():
    check(List[Int]([1]), List[Int]([2]))
