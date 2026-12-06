# error: invalid call to '__init__': lacking evidence to prove correctness
# error: origin_of(local)
from fp.callables import BinarySignature

def select[a: ImmOrigin, b: ImmOrigin](ref[a] source: List[Int], ref[b] owner: List[Int]) -> Span[Int, a]:
    comptime View = Span[Int, a]
    var view = Span(source)
    def choose(var first: View, var second: View) {ref owner} -> View:
        _ = len(owner)
        _ = second
        return first
    return BinarySignature[View, View, View].capture(choose)(view, view)

def wrong[o: ImmOrigin](ref[o] owner: List[Int]) -> Span[Int, o]:
    var local: List[Int] = [1]
    return select(local, owner)

def main(): pass
