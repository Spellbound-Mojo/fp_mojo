# error: invalid call to '__init__': lacking evidence to prove correctness
# error: identical(origin_of(o["element"]), ImmUntrackedOrigin)
from fp.effects.async_runtime import Queue
from async_coordination import value

def escape[o: ImmOrigin](ref[o] owner: List[Int]) raises -> Span[Int, ImmUntrackedOrigin]:
    var queue = Queue[type_of(Span(owner))](1)
    _ = value(queue.offer[Int](Span(owner)))
    return value(queue.take[Int]())

def main() raises:
    var owner = List[Int]([13, 17])
    _ = escape(owner)
