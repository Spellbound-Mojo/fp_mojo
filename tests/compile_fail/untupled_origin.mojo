# error: cannot implicitly convert
# error: origin_of(local["element"])
from fp.functions import untupled
def keep[T: Movable & Deinitable](var pair: Tuple[T, T]) -> Tuple[T, T]: return pair^
def projected[v: ImmOrigin](view: Span[Int, v]) -> Tuple[Span[Int, v], Span[Int, v]]:
    comptime View = type_of(view)
    var pointer: def(var Tuple[View, View]) thin -> Tuple[View, View] = keep[View]
    return untupled(pointer)(view, view)

def wrong[o: ImmOrigin](ref[o] owner: List[Int]) -> Tuple[Span[Int, o], Span[Int, o]]:
    var local: List[Int] = [1]
    return projected(Span(local).as_imm())

def main(): pass
