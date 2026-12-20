# error: invalid call to '__init__': lacking evidence to prove correctness
# error: origin_of(local["element"])
from fp.control import while_loop_mut
from fp.callables import MutableUnary, BorrowSignature
@fieldwise_init
struct Keep[o: ImmOrigin](MutableUnary):
    comptime Arg = Span[Int, Self.o]
    comptime Out = Self.Arg
    def call_mut(mut self, var view: Self.Arg) -> Self.Out: return view

def projected(owner: List[Int]) -> type_of(Span(owner)):
    comptime View = type_of(Span(owner))
    def more(value: View) -> Bool: return False
    var body = Keep[View.origin]()
    return while_loop_mut(BorrowSignature[View, Bool].capture(more), body, View(owner))
def wrong[o: ImmOrigin](ref[o] owner: List[Int]) -> Span[Int, o]:
    var local: List[Int] = [1]
    return projected(local)
def main(): pass
