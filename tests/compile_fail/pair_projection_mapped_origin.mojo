# error: cannot implicitly convert
# error: origin_of(local["element"])
from fp.functions import first
def identity[T: Movable & Deinitable](var value: T) -> T: return value^
def increment(value: Int) -> Int: return value + 1
def projected[v: ImmOrigin](view: Span[Int, v]) -> Tuple[Span[Int, v], Int]:
    comptime View = type_of(view)
    var pointer: def(var View) thin -> View = identity[View]
    return first[Int](pointer)((view, 9))
def wrong[o: ImmOrigin](ref[o] owner: List[Int]) -> Tuple[type_of(Span(owner)), Int]:
    var local: List[Int] = [1]
    return projected(Span(local))
def main(): pass
