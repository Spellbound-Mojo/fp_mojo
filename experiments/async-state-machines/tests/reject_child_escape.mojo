# error: cannot implicitly convert
from fp.effects import Outcome
from fp.effects._async.kernel import run
from foundation import Borrowed, both

def escape() -> Outcome[Tuple[Span[Int, ImmUntrackedOrigin], Span[Int, ImmUntrackedOrigin]], Span[Int, ImmUntrackedOrigin]]:
    var owner = List[Int]([13, 17])
    return run(both(Borrowed(Span(owner), 0, False), Borrowed(Span(owner), 0, False)))

def main():
    _ = escape()
