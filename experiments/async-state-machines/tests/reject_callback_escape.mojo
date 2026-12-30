# error: cannot implicitly convert
from fp.effects import Outcome
from fp.effects._async.callbacks import callback
from fp.effects._async.composition import pure
from fp.effects._async.kernel import run
from callback_origins import BorrowRegister

def registered[o: ImmOrigin](ref[o] owner: List[Int]) -> Outcome[type_of(Span(owner)), type_of(Span(owner))]:
    var unit: NoneType = None
    return run(callback(BorrowRegister(Pointer(to=owner), False), pure[type_of(Span(owner))](unit)))

def escape() -> Outcome[Span[Int, ImmUntrackedOrigin], Span[Int, ImmUntrackedOrigin]]:
    var owner = List[Int]([13, 17])
    return registered(owner)

def main():
    _ = escape()
