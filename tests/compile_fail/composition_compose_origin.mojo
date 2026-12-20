# error: invalid call to '__init__': lacking evidence to prove correctness
# error: origin_of(local["element"])
from fp.functions import flow, Identity
def identity[T: Movable & Deinitable](var value: T) -> T: return value^
def projected[v: ImmOrigin](view: Span[Int, v]) -> Span[Int, v]:
    comptime View = type_of(view)
    var pointer: def(var View) thin -> View = identity[View]
    return flow(Identity[View](), Identity[View]()).compose(pointer)(view)

def wrong[o: ImmOrigin](ref[o] outer: List[Int]) -> Span[Int, o]:
    var local: List[Int] = [1]
    return projected(Span(local).as_imm())

def main(): pass
