# error: identical(Pointer[Int, origin_of(a)], Pointer[Int, b])
# error: invalid call to '__init__': lacking evidence to prove correctness
from context_ap_contract_support import forward, Plus, Consuming, Missing, KeepMove, MoveState, View
from fp.algebra import OptionalFamily, ListFamily, ResultFamily
from fp.data import Result, Ok

def mismatch[a: ImmOrigin,b: ImmOrigin](ref[a] first: Int,ref[b] second: Int) raises Pointer[Int,a] -> Optional[Pointer[Int,b]]:
    return forward[OptionalFamily](Optional(View[a](False)),Optional(Pointer(to=first)))
def main(): pass
