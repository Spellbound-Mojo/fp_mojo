# error: cannot implicitly convert
from fp.effects import resource, EffectFailure
from fp.callables import OnceUnary
from fp.data import Result
@fieldwise_init
struct Release[o: ImmOrigin](OnceUnary):
    var error: Span[Int,Self.o]
    comptime Arg = Int
    comptime Out = NoneType
    comptime Error = Span[Int,Self.o]
    def call_once(deinit self, var value: Int) raises Self.Error -> NoneType: raise self.error
def acquired() -> Int: return 7
def run[v: ImmOrigin](view: Span[Int, v]) -> Result[NoneType,EffectFailure[Span[Int, v]]]:
    return resource[Span[Int, v]](acquired,Release(view)).use_void()
def escape() -> Result[NoneType,EffectFailure[Span[Int,ImmUntrackedOrigin]]]:
    var owner = List[Int]([71])
    return run(Span(owner))
def main(): _ = escape()
