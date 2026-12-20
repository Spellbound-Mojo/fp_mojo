# A library callable keeps its exact error origin; it cannot escape as another origin.
# error: invalid call to '__init__': lacking evidence to prove correctness
# error: identical(origin_of(left["element"]), origin_of(right["element"]))
from fp.functions import pipeline
from fp.algebra import OptionalFamily
from fp.callables import BorrowCallable
@fieldwise_init
struct EFErrorOrigin[o: ImmOrigin](BorrowCallable):
    var error: Span[Int, Self.o]
    comptime Payload = Int
    comptime Result = Optional[Bool]
    comptime Failure = Span[Int, Self.o]
    def invoke(self, ref x: Int) raises Self.Failure -> Self.Result: raise self.error
def mismatch(left: List[Int],right: List[Int]) raises type_of(Span(right)):
    var xs: List[Int] = [1]
    _ = pipeline(xs^).any_effect[OptionalFamily](EFErrorOrigin(Span(left)))
def main():
    var left: List[Int] = [1]
    var right: List[Int] = [2]
    try: mismatch(left, right)
    except: pass
