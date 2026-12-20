# error: invalid call to '__init__': lacking evidence to prove correctness
# error: origin_of(local["element"])
from fp.functions import tupled
def first[T: Movable & Deinitable](var left: T, var right: T) -> T: return left^
def projected[v: ImmOrigin](view: Span[Int, v]) -> Span[Int, v]:
    comptime View = type_of(view)
    var pointer: def(var View, var View) thin -> View = first[View]
    return tupled(pointer)((view, view))

def wrong[o: ImmOrigin](ref[o] owner: List[Int]) -> Span[Int, o]:
    var local: List[Int] = [1]
    return projected(Span(local).as_imm())

def main(): pass
