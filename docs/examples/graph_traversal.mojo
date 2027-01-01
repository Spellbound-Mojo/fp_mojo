"""Count node occurrences in a tree and in a graph with a shared child."""
from fp.adt import (
    BorrowVisitor, Cases, Data, FoldHandler, GraphFoldHandler, GraphScratch,
    GraphView, GraphVisitor, Indirect, Node, Owned, OwnedNode, Value,
    borrowed_visit, bottom_up_fold, dag_fold, dag_fold_memoized, dag_visit,
    structural_eq, structural_hash,
)
from std.testing import assert_equal, assert_true


@fieldwise_init
struct Leaf(Copyable, Equatable, Hashable):
    var label: Int


@fieldwise_init
struct Branch[R: Value](Movable):
    var left: Self.R
    var right: Self.R


struct Tree(Data):
    comptime Layer[R: Value] = Cases[Leaf, Branch[R]]


@fieldwise_init
struct Leaves(BorrowVisitor):
    var count: Int

    def visit[C: Value](mut self, ref payload: C):
        comptime if C == Leaf:
            self.count += 1


@fieldwise_init
struct Size(FoldHandler, GraphFoldHandler):
    comptime Error = Never
    comptime Node = Int
    comptime Result = Int

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) -> Int:
        var size = 1
        for child in children:
            size += child
        return size

    def fold(mut self, node: Int, state: NoneType, children: Span[Int, _]) -> Int:
        return self.fold(node, children)


# Every level has two edges to the same child one level down.
@fieldwise_init
struct Levels(GraphView):
    comptime Node = Int

    def node_key(self, node: Int) -> UInt64:
        return UInt64(node)

    def child_count(self, node: Int) -> Int:
        return 0 if node == 0 else 2

    def child(self, node: Int, index: Int) -> Int:
        return node - 1


@fieldwise_init
struct Record(GraphVisitor):
    comptime Node = Int
    var order: List[Int]

    def visit(mut self, node: Int) -> Bool:
        self.order.append(node)
        return True


def main() raises:
    var shared = Indirect(Leaf(5))
    var second = shared.copy()
    assert_equal(second.deref().label, 5)
    var unique = Owned(Leaf(7))
    assert_equal(unique.deref().label, 7)

    var tree = Node[Tree](Branch(Node[Tree](Leaf(5)), Node[Tree](Leaf(7))))
    var leaves = Leaves(0)
    borrowed_visit(tree, leaves)
    assert_equal(leaves.count, 2)
    var size = bottom_up_fold(tree, Size())
    assert_equal(size, 3)
    var other = Node[Tree](Branch(Node[Tree](Leaf(5)), Node[Tree](Leaf(7))))
    assert_true(structural_eq(tree, other))
    assert_equal(structural_hash(tree), structural_hash(other))
    var owned_tree = OwnedNode[Tree](Branch(OwnedNode[Tree](Leaf(5)), OwnedNode[Tree](Leaf(7))))
    assert_equal(bottom_up_fold(owned_tree, Size()), 3)

    var graph = Levels()
    var record = Record(List[Int]())
    dag_visit(graph, 2, record)
    assert_equal(record.order, [2, 1, 0, 0, 1, 0, 0])
    var counter = Size()
    var occurrences = dag_fold(graph, 2, counter)
    assert_equal(occurrences, 7)
    var scratch = GraphScratch[Int](64)
    var cached = dag_fold_memoized(graph, 2, counter, scratch)
    assert_equal(cached, occurrences)
    print(leaves.count, size, occurrences)
