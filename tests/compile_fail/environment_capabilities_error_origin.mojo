# error: identical(origin_of(left), origin_of(right)) and identical(origin_of(left), origin_of(right))
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.effects import Reader, StateT, LiftLocal, ask, local, run
from fp.callables import BorrowOnceCallable
@fieldwise_init
struct Reject[o: ImmOrigin](BorrowOnceCallable):
    var view: Span[Int, Self.o]
    comptime Payload = Int
    comptime Result = Int
    comptime Failure = Span[Int, Self.o]
    def invoke_once(deinit self, ref value: Int) raises Self.Failure -> Int: raise self.view

def bad(left: List[Int], right: List[Int]) raises Span[Int, origin_of(left)]:
    comptime R = Reader[Int]
    comptime S = StateT[R, Int]
    comptime C = LiftLocal[S, R]
    var base = run[S](local[C](ask[C](), Reject[origin_of(right)](Span(right))), 0)
    _ = run[R](base^, 1)
def main() raises:
    var left: List[Int] = [1]
    var right: List[Int] = [2]
    try: bad(left, right)
    except: pass
