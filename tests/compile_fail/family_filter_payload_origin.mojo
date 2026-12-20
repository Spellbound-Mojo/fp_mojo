# error: cannot implicitly convert
from fp.callables import BorrowMutableCallable
from fp.functions import pipeline
@fieldwise_init
struct Keep[o: ImmOrigin](BorrowMutableCallable):
    comptime Payload = Span[Int, Self.o]
    comptime Result = Bool
    def invoke_mut(mut self, ref value: Self.Payload) -> Bool: return True

def wrong[o: ImmOrigin](ref[o] source: List[Int]) -> List[Span[Int, o]]:
    var local: List[Int] = [1, 2]
    comptime View = type_of(Span(local).as_imm())
    var values: List[View] = [Span(local)]
    return pipeline(values^).filter(Keep[View.origin]()).get()
def main(): pass
