# error: constraint
from fp.functions import pipeline
from fp.data import Result, Ok
from fp.callables import Unary
@fieldwise_init
struct APView[o: ImmOrigin](Unary):
    comptime Arg = Span[Int, Self.o]
    comptime Out = Int
    def call(self, var arg: Self.Arg) -> Int: return arg[0]
def mismatch(left: List[Int],right: List[Int]):
    _ = pipeline(Result[APView[type_of(Span(left)).origin],String](Ok(APView[type_of(Span(left)).origin]()))).ap(Result[type_of(Span(right)),String](Ok(Span(right)))).get()
def main(): mismatch([1],[2])
