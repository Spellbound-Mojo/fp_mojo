"""Target operation errors stop collection at the exact source-pull boundary."""
from fp.algebra import traverse, ListFamily
from fp.callables import Unary
from fp.iteration import fold_effect
from std.iter import IterableOwned
from std.builtin.rebind import rebind
from std.memory import ArcPointer
from std.testing import assert_equal
from algebra_support.external import PublicMonad
from algebra_support.box import Box, BoxMonad
from algebra_support.iterators import Counted
from context_fold_contract_support import Add

@fieldwise_init
struct Produce(Unary):
    var calls:ArcPointer[Int]
    comptime Arg=Int
    comptime Out=Box[Int]
    def call(self,var item:Int)->Box[Int]:
        self.calls[]+=1
        return Box(item)

def check[stage:Int]() raises:
    comptime M=PublicMonad[BoxMonad,stage]
    var calls=ArcPointer(Int(0))
    var pulls=0
    var code=0
    try:
        _=traverse[M, ListFamily](Counted(Pointer(to=pulls),0,5),Produce(calls))
    except error:
        comptime assert type_of(error)==Int
        code=rebind[Int](error)
    assert_equal(code,701+stage)
    # A failed map follows one pull and callback; a failed combination precedes any pull.
    assert_equal(pulls,1 if stage==1 else 0)
    assert_equal(calls[],1 if stage==1 else 0)

@fieldwise_init
struct FoldSource[o: MutOrigin](IterableOwned):
    comptime IteratorOwnedType = Counted[Self.o]
    var opens: ArcPointer[Int]
    var pulls: Pointer[Int, Self.o]
    var length: Int
    def __iter__(var self) -> Self.IteratorOwnedType:
        self.opens[] += 1
        return Counted(self.pulls, 0, self.length)

def check_fold[stage: Int](length: Int) raises:
    # This carrier looks exactly like ListFamily's. Its map can still fail
    # before even the first pull, including on an empty source.
    comptime M = PublicMonad[ListFamily, stage]
    var opens = ArcPointer(0)
    var pulls = 0
    var source = FoldSource(opens, Pointer(to=pulls), length)
    var code = 0
    try:
        _ = fold_effect[M](source^, 0, Add[ListFamily]())
    except error:
        comptime assert type_of(error) == Int
        code = rebind[Int](error)
    assert_equal(code, 701 + stage)
    assert_equal(opens[], 1)
    assert_equal(pulls, 0 if stage == 1 else 1)

def main() raises:
    check_fold[1](0)
    check_fold[1](3)
    check_fold[2](3)
    check[1]()
    check[3]()
    print("external target failures: exact map/combination errors and pull boundaries")
