# error: invalid call to '__init__': lacking evidence to prove correctness
# error: identical(origin_of(owner["element"]), ImmUntrackedOrigin)
from foundation import Borrowed
from fp.effects._async.kernel import run


def escape() -> Span[Int, ImmUntrackedOrigin]:
    var owner = List[Int]([13, 17])
    var outcome = run(Borrowed(Span(owner), 0, False))
    return outcome.take()._take_ok()


def main():
    _ = escape()
