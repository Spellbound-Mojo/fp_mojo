# error: @9 function instantiation failed
# error: comptime assert _CallbackUnit[Self.C.Value] and Self.C.Error == Self.Error
from std.memory import ArcPointer
from callbacks import Register
from fp.effects._async.callbacks import Completion, callback
from fp.effects._async.composition import pure
from fp.effects._async.kernel import run

def main():
    var unit: NoneType = None
    _ = run(callback(Register(ArcPointer(Optional[Completion[Int, Int]]()), ArcPointer(List[Int]([0, 0])), 1, False), pure[String](unit)))
