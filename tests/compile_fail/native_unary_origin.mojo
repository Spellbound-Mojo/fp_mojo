# error: origin_of(anchor["element"])
from fp.callables import as_unary

def identity[V: Movable & Deinitable](var value: V) -> V:
    return value^

def check[local: ImmOrigin](anchor: List[Int], view: Span[Int, local]):
    var other = Span(anchor)
    comptime View = type_of(view)
    var pointer: def(var View) thin -> View = identity[View]
    var callback = as_unary(pointer)
    var wrong: type_of(other) = callback(view)
    _ = wrong

def main():
    var first: List[Int] = [3]
    var second: List[Int] = [7]
    check(first, Span(second))
