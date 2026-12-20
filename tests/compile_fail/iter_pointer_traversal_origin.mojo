# error: cannot implicitly convert
# error: origin_of(other["element"])
from fp.iteration import iterated
def wrong[v: ImmOrigin](view: Span[Int, v], other: List[Int]) -> Optional[List[type_of(Span(other))]]:
    comptime View = type_of(view)
    def keep(var value: View) -> Optional[View]: return Optional(value)
    var pointer: def(var View) thin -> Optional[View] = keep
    return iterated(List[View]([view])).traverse(pointer)
def main():
    var owner: List[Int] = [1]
    var other: List[Int] = [2]
    _ = wrong(Span(owner), other)
