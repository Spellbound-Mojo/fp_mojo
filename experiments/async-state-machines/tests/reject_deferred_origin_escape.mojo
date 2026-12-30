# error: invalid call to '__init__': lacking evidence to prove correctness
# error: identical(origin_of(o["element"]), ImmUntrackedOrigin)
from fp.effects.async_runtime import Deferred
from async_coordination import value

def escape[o: ImmOrigin](ref[o] owner: List[Int]) -> Span[Int, ImmUntrackedOrigin]:
    var deferred = Deferred[type_of(Span(owner))]()
    _ = value(deferred.complete[Int](Span(owner)))
    return value(deferred.get[Int]())

def main():
    var owner = List[Int]([13, 17])
    _ = escape(owner)
