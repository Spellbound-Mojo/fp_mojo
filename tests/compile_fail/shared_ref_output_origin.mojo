# error: identical(o, origin_of(local["element"])) and identical(origin_of(o), origin_of(local["element"]))
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.callables import shared_ref,call_once
from shared_defaults_support import Factory
def wrong[o:ImmOrigin](ref[o] owner:List[Int]) -> Span[Int,o]:
    var local:List[Int]=[1]
    var factory=Factory(Span(local))
    return call_once(shared_ref(factory))
def main():
    var owner:List[Int]=[2]
    _=wrong(owner)
