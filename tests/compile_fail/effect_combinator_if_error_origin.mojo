from fp.functions import pipeline
# Library branches keep their exact error origin; it cannot escape as another origin.
# error: invalid call to '__init__': lacking evidence to prove correctness
# error: identical(origin_of(left["element"]), origin_of(right["element"]))
from fp.data import Result, Ok
from fp.callables import OnceThunk

@fieldwise_init
struct EFBadBranchError[o: ImmOrigin](OnceThunk):
    var error: Span[Int, Self.o]
    comptime Out = Result[Int, String]
    comptime Error = Span[Int, Self.o]
    def call_once(deinit self) raises Self.Error -> Self.Out:
        raise self.error

def mismatch(left: List[Int], right: List[Int]) raises type_of(Span(right)):
    _ = pipeline(Result[Bool, String](Ok(True))).if_effect(
        EFBadBranchError(Span(left)), EFBadBranchError(Span(left))).get()

def main():
    var left: List[Int] = [1]
    var right: List[Int] = [2]
    try: mismatch(left, right)
    except: pass
