# error: origin_of(local["element"])
from fp.functions import kleisli
from fp.algebra import ResultFamily, OptionalFamily, ListFamily
from fp.data import Result, Ok
from fp.callables import MutableUnary, OnceUnary, Unary
from fp.effects import Reader, run
def projected[v: ImmOrigin](view: Span[Int, v]) -> Optional[Span[Int, v]]:
    comptime View = type_of(view)
    def wrap(var x:View) -> Optional[View]: return Optional(x)
    return kleisli[OptionalFamily](wrap).call_once(view)

def bad[o:ImmOrigin](ref[o] outer: List[Int]) -> Optional[Span[Int,o]]:
    var local:List[Int] = [1]
    return projected(Span(local).as_imm())

def main(): pass
