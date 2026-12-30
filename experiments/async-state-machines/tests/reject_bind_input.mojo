# error: @9 function instantiation failed
# error: comptime assert Self.F.Arg == Self.Input and _OnceUnaryAvailable[Self.F]
from fp.effects._async.composition import pure, bind
from fp.effects._async.kernel import run
from composition import Transfer
from foundation import Failure
from std.memory import ArcPointer

def main():
    _ = run(bind(pure[Failure](7), Transfer(ArcPointer(0), False)))
