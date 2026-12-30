from fp.data import Left
from fp.effects._async.composition import pure
from fp.effects._async.kernel import run
from foundation import race_first as race, timeout_after as timeout_to
from foundation import Borrowed, check

def exercise[o: ImmOrigin](ref[o] owner: List[Int]):
    comptime View = type_of(Span(owner))
    var winner = run(race(Borrowed(Span(owner), 0, False), Borrowed(Span(owner), 0, False)))
    check(winner.take()._take_ok().unwrap[Left[View]]().into_payload()[1] == 17, "race retains borrowed value origin")
    var failed = run(race(Borrowed(Span(owner), 0, True), Borrowed(Span(owner), 0, False)))
    check(failed.take()._take_err().errors.first()[0] == 13, "race retains borrowed error origin")
    var timeout = run(timeout_to(Borrowed(Span(owner), 0, False), 0, pure[View](Span(owner))))
    check(timeout.take()._take_ok()[1] == 17, "timeout fallback retains external origin")

def main():
    var owner = List[Int]([13, 17])
    exercise(owner)
    print("racing origins: borrowed winners, errors, and fallback values")
