"""Custom `InductiveUnion` types with `Owned` (move-only) and `Indirect` (shared DAG)."""
from std.builtin.rebind import rebind
from std.testing import assert_equal, assert_true
from fp.adt import (
    BorrowVisitor,
    Cases,
    FoldHandler,
    Indirect,
    InductiveUnion,
    Owned,
    Value,
    borrowed_visit,
    borrowed_visit_memoized,
    bottom_up_fold,
    bottom_up_fold_memoized_mut,
    structural_eq,
)


# Move-only metadata proving `OwnedTree` never needs `Copyable`.
struct Token(Movable, Deinitable):
    var weight: Int

    def __init__(out self, weight: Int):
        self.weight = weight


@fieldwise_init
struct OwnedLeaf(Copyable, Equatable):
    var value: Int


@fieldwise_init
struct OwnedAdd(Movable):
    var left: Owned[OwnedTree]
    var right: Owned[OwnedTree]


@fieldwise_init
struct OwnedTagged(Movable):
    var child: Owned[OwnedTree]
    var token: Token


struct OwnedTree(InductiveUnion, Movable):
    comptime Cases = Cases[OwnedLeaf, OwnedAdd, OwnedTagged]
    comptime Child = Owned[OwnedTree]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def __deinit__(deinit self):
        pass

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


@fieldwise_init
struct SharedLit(Copyable, Equatable):
    var value: Int


@fieldwise_init
struct SharedAdd(Movable):
    var left: Indirect[SharedExpr]
    var right: Indirect[SharedExpr]


struct SharedExpr(InductiveUnion, Movable):
    comptime Cases = Cases[SharedLit, SharedAdd]
    comptime Child = Indirect[SharedExpr]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def __deinit__(deinit self):
        pass

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


@fieldwise_init
struct SumAll(FoldHandler):
    comptime Result = Int
    var steps: Int

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) -> Int:
        self.steps += 1
        comptime if C == OwnedLeaf:
            return rebind[OwnedLeaf](payload).value
        elif C == OwnedTagged:
            return children[0] + rebind[OwnedTagged](payload).token.weight
        elif C == SharedLit:
            return rebind[SharedLit](payload).value
        var total = 0
        for child in children:
            total += child
        return total


@fieldwise_init
struct NodeCounter(BorrowVisitor):
    var count: Int

    def visit[C: Value](mut self, ref payload: C):
        self.count += 1


def main() raises:
    # 1. Move-only `OwnedTree` with unique heap children and deep iterative teardown.
    var small = OwnedTree(
        OwnedAdd(
            Owned(OwnedTree(OwnedLeaf(10))),
            Owned(OwnedTree(OwnedTagged(Owned(OwnedTree(OwnedLeaf(25))), Token(7)))),
        )
    )
    var small_sum = bottom_up_fold(small, SumAll(0))
    var seen = NodeCounter(0)
    borrowed_visit(small, seen)
    assert_equal(small_sum, 42)
    assert_equal(seen.count, 4)

    var deep = OwnedTree(OwnedLeaf(0))
    for _ in range(20000):
        deep = OwnedTree(OwnedAdd(Owned(deep^), Owned(OwnedTree(OwnedLeaf(1)))))
    var deep_sum = bottom_up_fold(deep, SumAll(0))
    assert_equal(deep_sum, 20000)

    # 2. Shared `Indirect` DAG: 30 doublings = 2^30 paths, 31 unique nodes.
    var shared = Indirect(SharedExpr(SharedLit(1)))
    for _ in range(30):
        shared = Indirect(SharedExpr(SharedAdd(shared.copy(), shared.copy())))
    var eval_dag = SumAll(0)
    var dag_total = bottom_up_fold_memoized_mut(shared.deref(), eval_dag)
    var unique_nodes = NodeCounter(0)
    borrowed_visit_memoized(shared.deref(), unique_nodes)
    assert_equal(dag_total, 1 << 30)
    assert_equal(eval_dag.steps, 31)
    assert_equal(unique_nodes.count, 31)

    # 3. Structural equality across two separately built `SharedExpr` values.
    var a = SharedExpr(SharedAdd(Indirect(SharedExpr(SharedLit(2))), Indirect(SharedExpr(SharedLit(3)))))
    var b = SharedExpr(SharedAdd(Indirect(SharedExpr(SharedLit(2))), Indirect(SharedExpr(SharedLit(3)))))
    assert_true(structural_eq(a, b))

    print("owned:", small_sum, seen.count, deep_sum)
    print("shared dag:", dag_total, "steps:", eval_dag.steps, "unique:", unique_nodes.count)
    print("equal:", structural_eq(a, b))
