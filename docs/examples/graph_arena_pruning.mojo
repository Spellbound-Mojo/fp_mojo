"""Arena-backed DAG with `GraphView`, reusable `GraphScratch`, pruning, and stateful memoization."""
from std.testing import assert_equal, assert_true
from fp.adt import (
    GraphFoldHandler,
    GraphScratch,
    GraphView,
    GraphVisitor,
    dag_fold_memoized,
    dag_visit_memoized,
)


@fieldwise_init
struct ArenaNode(Copyable, Movable):
    var kind: Int  # 0 = leaf, 1 = scope (depth + 1), 2 = add
    var live: Bool
    var value: Int
    var left: Int
    var right: Int


struct ArenaGraph[o: ImmOrigin](GraphView):
    comptime Node = Int
    var nodes: Pointer[List[ArenaNode], Self.o]

    def __init__(out self, ref[Self.o] nodes: List[ArenaNode]):
        self.nodes = Pointer(to=nodes)

    def node_key(self, node: Int) -> UInt64:
        return UInt64(node)

    def child_count(self, node: Int) -> Int:
        var kind = self.nodes[][node].kind
        return 0 if kind == 0 else 1 if kind == 1 else 2

    def child(self, node: Int, index: Int) -> Int:
        ref entry = self.nodes[][node]
        return entry.left if index == 0 else entry.right


struct FindValue[o: ImmOrigin](GraphVisitor):
    comptime Node = Int
    var nodes: Pointer[List[ArenaNode], Self.o]
    var target: Int
    var found: Bool
    var visits: Int

    def __init__(out self, ref[Self.o] nodes: List[ArenaNode], target: Int):
        self.nodes = Pointer(to=nodes)
        self.target = target
        self.found = False
        self.visits = 0

    def visit(mut self, node: Int) -> Bool:
        self.visits += 1
        ref entry = self.nodes[][node]
        if not entry.live:
            return False
        if entry.kind == 0 and entry.value == self.target:
            self.found = True
            return False
        return True

    def should_stop(self) -> Bool:
        return self.found


struct DepthWeightedFold[o: ImmOrigin](GraphFoldHandler):
    comptime Node = Int
    comptime Result = Int
    comptime State = UInt32
    var nodes: Pointer[List[ArenaNode], Self.o]
    var fold_calls: Int

    def __init__(out self, ref[Self.o] nodes: List[ArenaNode]):
        self.nodes = Pointer(to=nodes)
        self.fold_calls = 0

    def state_key(self, state: UInt32) -> UInt64:
        return UInt64(state)

    def enter(mut self, node: Int, state: UInt32) -> Optional[Int]:
        if not self.nodes[][node].live:
            return Optional(0)
        return None

    def child_state(self, node: Int, state: UInt32, index: Int, child: Int) -> UInt32:
        if self.nodes[][node].kind == 1:
            return state + 1
        return state

    def fold(mut self, node: Int, state: UInt32, children: Span[Int, _]) -> Int:
        self.fold_calls += 1
        ref entry = self.nodes[][node]
        if entry.kind == 0:
            return entry.value + Int(state) * 10
        if entry.kind == 1:
            return children[0]
        return children[0] + children[1]


def main() raises:
    var nodes = List[ArenaNode]()
    nodes.append(ArenaNode(0, True, 3, -1, -1))    # 0: live leaf(3)
    nodes.append(ArenaNode(1, True, 0, 0, -1))     # 1: scope(0) -> evaluates leaf 0 at depth 1 (= 13)
    nodes.append(ArenaNode(0, False, 99, -1, -1))  # 2: inactive leaf (pruned)
    nodes.append(ArenaNode(2, True, 0, 0, 1))      # 3: add(0 at depth 0, 1 at depth 0) = 3 + 13 = 16
    nodes.append(ArenaNode(2, True, 0, 3, 2))      # 4: add(3, pruned 2) = 16
    nodes.append(ArenaNode(2, True, 0, 4, 1))      # 5: add(4, shared 1) = 16 + 13 = 29

    var graph = ArenaGraph[origin_of(nodes)](nodes)

    # 1. Context-dependent memoized fold: leaf 0 runs once at depth 0 and once at depth 1.
    var fold_scratch = GraphScratch[Int](32)
    var eval1 = DepthWeightedFold(nodes)
    var total = dag_fold_memoized(graph, 5, eval1, UInt32(0), fold_scratch)
    assert_equal(total, 29)
    assert_equal(eval1.fold_calls, 6)

    # Reusing `fold_scratch` resets in O(1) without reallocating.
    var eval2 = DepthWeightedFold(nodes)
    var again = dag_fold_memoized(graph, 5, eval2, UInt32(0), fold_scratch)
    assert_equal(again, 29)

    # 2. Early-stopping visitor search with `keep_memo` scratch reuse.
    var visit_scratch = GraphScratch[UInt8](32)
    var search = FindValue(nodes, target=3)
    dag_visit_memoized(graph, 5, search, visit_scratch)
    assert_true(search.found)
    assert_equal(search.visits, 4)

    var repeat = FindValue(nodes, target=3)
    dag_visit_memoized(graph, 5, repeat, visit_scratch, keep_memo=True)
    assert_equal(repeat.visits, 0)

    print("fold:", total, "calls:", eval1.fold_calls, "again:", again)
    print("search found:", search.found, "visits:", search.visits, "cached visits:", repeat.visits)
