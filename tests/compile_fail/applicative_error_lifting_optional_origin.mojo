# error: constraint
from fp.algebra import ResultFamily, ListFamily, StringMonoid, ListMonoid, fail, pure
from fp.effects import ReaderT, StateT, WriterT, OptionalT, ResultT, action, run
from fp.functions import pipeline
from fp.data import Result, Ok
def bad(left: List[Int], right: List[Int]):
    comptime L = type_of(Span(left))
    comptime R = type_of(Span(right))
    comptime O = OptionalT[ResultFamily[L]]
    def restore(var error: L) -> Result[Optional[Int], R]: return Ok(Optional(1))
    _ = pipeline[O](fail[O, Int](Span(left))).or_else(restore).get()
def main(): bad([1], [2])
