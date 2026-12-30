# error: invalid call to '__init__': lacking evidence to prove correctness
# error: identical(origin_of(o["element"]), ImmUntrackedOrigin)
from fp.effects._async.finalization import uncancelable
from fp.effects._async.composition import pure
from fp.effects._async.kernel import run
def escape[o: ImmOrigin](ref[o] owner: List[Int]) -> Span[Int, ImmUntrackedOrigin]:
    var outcome = run(uncancelable(pure[Int](Span(owner))))
    return outcome.take()._take_ok()
def main():
    var owner = List[Int]([13, 17])
    _ = escape(owner)
