# error: cannot implicitly convert
# error: origin_of(local["element"])
from fp.functions import split
def identity[T: Movable & Deinitable](var value: T) -> T: return value^

def projected[x: ImmOrigin, y: ImmOrigin](a: Span[Int, x], b: Span[Int, y]) -> Tuple[Span[Int, x], Span[Int, y]]:
    comptime A = type_of(a)
    comptime B = type_of(b)
    var f: def(var A) thin -> A = identity[A]
    var g: def(var B) thin -> B = identity[B]
    return split(f, g)((a, b))
def wrong[o: ImmOrigin](ref[o] owner: List[Int]) -> Tuple[type_of(Span(owner)), type_of(Span(owner))]:
    var local: List[Int] = [1]
    return projected(Span(owner), Span(local))
def main(): pass
