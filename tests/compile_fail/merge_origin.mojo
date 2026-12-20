# error: cannot implicitly convert
# error: origin_of(local["element"])
from fp.functions import merge
def identity[T: Movable & Deinitable](var value: T) -> T: return value^
def projected[v: ImmOrigin](view: Span[Int, v]) -> Tuple[Span[Int, v], Span[Int, v]]:
    comptime View = type_of(view)
    var pointer: def(var View) thin -> View = identity[View]
    return merge(pointer, pointer)(view)
def wrong[o: ImmOrigin](ref[o] owner: List[Int]) -> Tuple[type_of(Span(owner)), type_of(Span(owner))]:
    var local: List[Int] = [1]
    return projected(Span(local))
def main(): pass
