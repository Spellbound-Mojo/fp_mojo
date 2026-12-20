# error: origin_of(anchor["element"])
from fp.data import Capture
@fieldwise_init
struct Fault(Movable):
    var code:Int
@fieldwise_init
struct Other(Movable):
    var code:Int
@fieldwise_init
struct Token(Movable):
    var value:Int
from fp.data import Result
def callback[V:Copyable & Deinitable](mut state:V,var flag:Bool) raises V->V:
    if flag:raise state.copy()
    return state.copy()
def check[local: ImmOrigin](anchor: List[Int], view: Span[Int, local]):
    var other=Span(anchor)
    comptime V = type_of(view)
    var pointer: def(mut V, var Bool) raises V thin -> V = callback[V]
    var adapter=Capture[V]().stateful(pointer,view)
    var bad:Result[type_of(other),type_of(other)]=adapter.run(True)
    _=bad^
def main():
    var a:List[Int]=[3]
    var b:List[Int]=[7]
    check(a,Span(b))
