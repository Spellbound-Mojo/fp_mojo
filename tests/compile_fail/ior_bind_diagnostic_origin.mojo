# error: constraint
from fp.data import Ior, Right, Both
from fp.algebra import flat_map, IorFamily, ListMonoid
def check(left: List[Int], right: List[Int]):
    comptime E = List[type_of(Span(left))]
    comptime Other = List[type_of(Span(right))]
    var borrowed = Span(right)
    def next_step(value: Int) {borrowed} -> Ior[Other, Int]:
        var issues = Other([borrowed])
        return Both(issues^, value)
    _ = flat_map[IorFamily[ListMonoid[type_of(Span(left))]]](Ior[E, Int](Right(1)), next_step)
def main():
    check(List[Int]([1]), List[Int]([2]))
