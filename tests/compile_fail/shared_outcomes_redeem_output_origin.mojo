# error: constraint
from fp.algebra import ResultFamily
from fp.functions import pipeline
from fp.data import Result, Ok
def bad(left: List[Int], right: List[Int]):
    comptime L = type_of(Span(left))
    comptime R = type_of(Span(right))
    def success(var value: L) -> L: return value
    def failure(var value: R) -> R: return value
    _ = pipeline[ResultFamily[R]](Result[L, R](Ok(Span(left)))).redeem(success, failure)
def main(): bad([1], [2])
