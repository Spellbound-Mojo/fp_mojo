# error: invalid call to '__init__': lacking evidence to prove correctness
# error: identical(origin_of(o["element"]), ImmUntrackedOrigin)
from fp.data import Left
from fp.effects.async_runtime import IO
from fp.effects._async.kernel import run
def escape[o: ImmOrigin](ref[o] owner: List[Int]) -> Span[Int, ImmUntrackedOrigin]:
    var outcome = run(IO[type_of(Span(owner)), Int].pure(Span(owner)).race(IO[Int, Int].pure(1)))
    return outcome.take()._take_ok().unwrap[Left[type_of(Span(owner))]]().into_payload()
def main():
    var owner = List[Int]([13, 17])
    _ = escape(owner)
