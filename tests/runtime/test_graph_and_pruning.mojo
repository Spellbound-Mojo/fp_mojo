"""Tests for `borrowed_visit_memoized`, `should_descend`/`enter` pruning, `_SmallStack`, and `GraphView`/`GraphScratch`."""
from std.testing import assert_equal, assert_false, assert_true
import fp
from std.memory import ArcPointer
from fp.adt._memo import _GenMemoTable, _MemoTable, _gen_memo_slot, _memo_slot
from fp.adt import (
    BorrowVisitor,
    Cases,
    Data,
    FoldHandler,
    GraphFoldHandler,
    GraphScratch,
    GraphView,
    GraphVisitor,
    Indirect,
    InductiveUnion,
    Node,
    Owned,
    Value,
    borrowed_visit,
    borrowed_visit_memoized,
    bottom_up_fold_memoized_mut,
    bottom_up_fold_mut,
    dag_fold,
    dag_fold_memoized,
    dag_visit,
    dag_visit_memoized,
    structural_eq,
)


# ----------------------------------------------------------------- InductiveUnion pruning & memoized visit

@fieldwise_init
struct GpLeaf(Copyable):
    var val: Int


@fieldwise_init
struct GpPair(Movable):
    var tag: Int
    var left: Indirect[GpExpr]
    var right: Indirect[GpExpr]


struct GpExpr(InductiveUnion, Movable):
    comptime Cases = Cases[GpLeaf, GpPair]
    comptime Child = Indirect[GpExpr]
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
struct GpSeq(Movable):
    var skip: Bool
    var items: List[Indirect[GpListExpr]]


struct GpListExpr(InductiveUnion, Movable):
    comptime Cases = Cases[GpLeaf, GpSeq]
    comptime Child = Indirect[GpListExpr]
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
struct GpErr(Copyable, Equatable):
    var code: Int


struct GpCountPruneVisitor(BorrowVisitor):
    var visited: Int
    var leaves: Int
    var prune_tag: Int

    def __init__(out self, prune_tag: Int = -1):
        self.visited = 0
        self.leaves = 0
        self.prune_tag = prune_tag

    def visit[C: Value](mut self, ref payload: C):
        self.visited += 1
        comptime if C == GpLeaf:
            self.leaves += rebind[GpLeaf](payload).val

    def should_descend[C: Value](mut self, ref payload: C) -> Bool:
        comptime if C == GpPair:
            return rebind[GpPair](payload).tag != self.prune_tag
        return True


struct GpFailVisitor(BorrowVisitor):
    comptime Error = GpErr
    var seen: Int

    def __init__(out self):
        self.seen = 0

    def visit[C: Value](mut self, ref payload: C) raises GpErr:
        self.seen += 1

    def should_descend[C: Value](mut self, ref payload: C) raises GpErr -> Bool:
        comptime if C == GpPair:
            if rebind[GpPair](payload).tag == 99:
                raise GpErr(99)
        return True


struct GpPruneFold(FoldHandler):
    comptime Result = Int
    var enter_calls: Int
    var fold_calls: Int
    var prune_tag: Int

    def __init__(out self, prune_tag: Int):
        self.enter_calls = 0
        self.fold_calls = 0
        self.prune_tag = prune_tag

    def enter[C: Value](mut self, ref payload: C) -> Optional[Int]:
        self.enter_calls += 1
        comptime if C == GpPair:
            if rebind[GpPair](payload).tag == self.prune_tag:
                return Optional(1000)
        elif C == GpSeq:
            if rebind[GpSeq](payload).skip:
                return Optional(500)
        return None

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) -> Int:
        self.fold_calls += 1
        comptime if C == GpLeaf:
            return rebind[GpLeaf](payload).val
        var s = 0
        for c in children:
            s += c
        return s


struct GpFailEnterFold(FoldHandler):
    comptime Result = Int
    comptime Error = GpErr

    def __init__(out self):
        pass

    def enter[C: Value](mut self, ref payload: C) raises GpErr -> Optional[Int]:
        comptime if C == GpPair:
            if rebind[GpPair](payload).tag == 77:
                raise GpErr(77)
        return None

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) raises GpErr -> Int:
        comptime if C == GpLeaf:
            return rebind[GpLeaf](payload).val
        return children[0] + children[1]


def test_borrowed_visit_memoized_and_pruning() raises:
    # 1. Exponential diamond DAG of height 25: 26 unique nodes, 2^25 paths!
    var cur = Indirect(GpExpr(GpLeaf(1)))
    for i in range(1, 26):
        cur = Indirect(GpExpr(GpPair(i, cur, cur)))
    var vis = GpCountPruneVisitor()
    borrowed_visit_memoized(cur.deref(), vis)
    assert_equal(vis.visited, 26)
    assert_equal(vis.leaves, 1)

    # The raw root has no incoming handle. Only its children can hit the memo.
    var scratch = GraphScratch[UInt8]()
    var forest = GpCountPruneVisitor()
    borrowed_visit_memoized(cur.deref(), forest, scratch)
    assert_equal(forest.visited, 26)
    borrowed_visit_memoized(cur.deref(), forest, scratch, keep_memo=True)
    assert_equal(forest.visited, 27)
    borrowed_visit_memoized(cur.deref(), forest, scratch)
    assert_equal(forest.visited, 53)

    # 2. Prune at tag == 10: visits 25..10 (16 nodes), never reaches leaf!
    var pvis = GpCountPruneVisitor(prune_tag=10)
    borrowed_visit_memoized(cur.deref(), pvis)
    assert_equal(pvis.visited, 16)
    assert_equal(pvis.leaves, 0)

    # 3. Unmemoized borrowed_visit with should_descend pruning on small tree
    var leaf = Indirect(GpExpr(GpLeaf(7)))
    var pruned = Indirect(GpExpr(GpPair(42, leaf, leaf)))
    var root = GpExpr(GpPair(1, pruned, leaf))
    var tvis = GpCountPruneVisitor(prune_tag=42)
    borrowed_visit(root, tvis)
    assert_equal(tvis.visited, 3)  # root, pruned(42), right leaf
    assert_equal(tvis.leaves, 7)

    # 4. Raising from should_descend stops immediately
    var bad = GpExpr(GpPair(99, leaf, leaf))
    var fvis = GpFailVisitor()
    var caught = 0
    try:
        borrowed_visit(bad, fvis)
    except e:
        caught = e.code
    assert_equal(caught, 99)
    assert_equal(fvis.seen, 1)


def test_fold_enter_pruning_and_smallstack_spillover() raises:
    # 1. Fixed-arity memoized DAG fold with `enter` pruning
    var cur = Indirect(GpExpr(GpLeaf(3)))
    for i in range(1, 20):
        cur = Indirect(GpExpr(GpPair(i, cur, cur)))
    var fh = GpPruneFold(prune_tag=15)
    var val = bottom_up_fold_memoized_mut(cur.deref(), fh)
    # Height 19 -> 18 -> 17 -> 16 -> 15 (returns 1000 immediately): 1000 * 2^4 = 16000
    assert_equal(val, 16000)
    # Only nodes 19, 18, 17, 16, 15 entered once each!
    assert_equal(fh.enter_calls, 5)
    assert_equal(fh.fold_calls, 4)

    # 2. Variable-arity List[Child] fold with `enter` pruning
    var l0 = Indirect(GpListExpr(GpLeaf(11)))
    var skip_items = List[Indirect[GpListExpr]]()
    skip_items.append(l0)
    skip_items.append(l0)
    var skipped = Indirect(GpListExpr(GpSeq(True, skip_items^)))
    var top_items = List[Indirect[GpListExpr]]()
    top_items.append(skipped)
    top_items.append(skipped)
    top_items.append(l0)
    var lroot = GpListExpr(GpSeq(False, top_items^))
    var lfh = GpPruneFold(prune_tag=-1)
    var lval = bottom_up_fold_memoized_mut(lroot, lfh)
    assert_equal(lval, 500 + 500 + 11)
    assert_equal(lfh.enter_calls, 3)  # top, skipped (memoized), l0
    assert_equal(lfh.fold_calls, 2)   # l0, top (skipped was pruned in enter)

    # 3. Error raised in `enter` unwinds cleanly
    var err_tree = GpExpr(GpPair(1, Indirect(GpExpr(GpLeaf(2))), Indirect(GpExpr(GpPair(77, Indirect(GpExpr(GpLeaf(3))), Indirect(GpExpr(GpLeaf(4))))))))
    var efh = GpFailEnterFold()
    var caught = 0
    try:
        _ = bottom_up_fold_mut(err_tree, efh)
    except e:
        caught = e.code
    assert_equal(caught, 77)

    # 4. _SmallStack spillover past inline_cap=64 (chain of depth 300)
    var chain = Indirect(GpExpr(GpLeaf(1)))
    for i in range(1, 301):
        chain = Indirect(GpExpr(GpPair(i, chain, Indirect(GpExpr(GpLeaf(1))))))
    var sv = GpCountPruneVisitor()
    borrowed_visit(chain.deref(), sv)
    assert_equal(sv.visited, 601)
    assert_equal(sv.leaves, 301)
    var sf = GpPruneFold(prune_tag=-1)
    assert_equal(bottom_up_fold_mut(chain.deref(), sf), 301)
    assert_true(structural_eq(chain.deref(), chain.deref()))


# ----------------------------------------------------------------- Arena GraphView + GraphScratch

@fieldwise_init
struct GpArenaNode(Copyable):
    var kind: Int      # 0=leaf, 1=binder (inc depth), 2=app
    var flag: Int      # 1 if subtree has target
    var val: Int
    var c0: Int
    var c1: Int


struct GpArenaGraph[o: ImmOrigin](GraphView):
    comptime Node = Int
    var nodes: Pointer[List[GpArenaNode], Self.o]

    def __init__(out self, ref[Self.o] nodes: List[GpArenaNode]):
        self.nodes = Pointer(to=nodes)

    def node_key(self, node: Int) -> UInt64:
        return UInt64(node)

    def child_count(self, node: Int) -> Int:
        var k = self.nodes[][node].kind
        if k == 0:
            return 0
        if k == 1:
            return 1
        return 2

    def child(self, node: Int, index: Int) -> Int:
        ref n = self.nodes[][node]
        return n.c0 if index == 0 else n.c1


struct GpFailingArenaGraph[o: ImmOrigin](GraphView):
    comptime Node = Int
    comptime Error = GpErr
    var nodes: Pointer[List[GpArenaNode], Self.o]
    var fail_node: Int

    def __init__(out self, ref[Self.o] nodes: List[GpArenaNode], fail_node: Int):
        self.nodes = Pointer(to=nodes)
        self.fail_node = fail_node

    def node_key(self, node: Int) -> UInt64:
        return UInt64(node)

    def child_count(self, node: Int) raises GpErr -> Int:
        if node == self.fail_node:
            raise GpErr(404)
        var k = self.nodes[][node].kind
        if k == 0:
            return 0
        if k == 1:
            return 1
        return 2

    def child(self, node: Int, index: Int) raises GpErr -> Int:
        ref n = self.nodes[][node]
        return n.c0 if index == 0 else n.c1


struct GpArenaVisitor[o: ImmOrigin](GraphVisitor):
    comptime Node = Int
    var nodes: Pointer[List[GpArenaNode], Self.o]
    var visited: Int
    var order: List[Int]
    var prune_val: Int

    def __init__(out self, ref[Self.o] nodes: List[GpArenaNode], prune_val: Int = -1):
        self.nodes = Pointer(to=nodes)
        self.visited = 0
        self.order = List[Int]()
        self.prune_val = prune_val

    def visit(mut self, node: Int) -> Bool:
        self.visited += 1
        self.order.append(node)
        return self.nodes[][node].val != self.prune_val


struct GpArenaStatefulFold[o: ImmOrigin](GraphFoldHandler):
    """Depth-sensitive fold: same node at different binder depths produces distinct memoized results."""
    comptime Node = Int
    comptime Result = Int
    comptime State = UInt32
    var nodes: Pointer[List[GpArenaNode], Self.o]
    var fold_calls: Int

    def __init__(out self, ref[Self.o] nodes: List[GpArenaNode]):
        self.nodes = Pointer(to=nodes)
        self.fold_calls = 0

    def state_key(self, state: UInt32) -> UInt64:
        return UInt64(state)

    def child_state(self, node: Int, state: UInt32, index: Int, child: Int) -> UInt32:
        if self.nodes[][node].kind == 1:
            return state + 1
        return state

    def fold(mut self, node: Int, state: UInt32, children: Span[Int, _]) -> Int:
        self.fold_calls += 1
        ref n = self.nodes[][node]
        if n.kind == 0:
            return n.val + Int(state) * 10
        if n.kind == 1:
            return children[0]
        return children[0] + children[1]


struct GpArenaPruneFold[o: ImmOrigin](GraphFoldHandler):
    """Stateless fold with `enter` pruning on `flag == 0`."""
    comptime Node = Int
    comptime Result = Int
    var nodes: Pointer[List[GpArenaNode], Self.o]
    var enter_calls: Int
    var fold_calls: Int

    def __init__(out self, ref[Self.o] nodes: List[GpArenaNode]):
        self.nodes = Pointer(to=nodes)
        self.enter_calls = 0
        self.fold_calls = 0

    def enter(mut self, node: Int, state: NoneType) -> Optional[Int]:
        self.enter_calls += 1
        if self.nodes[][node].flag == 0:
            return Optional(0)
        return None

    def fold(mut self, node: Int, state: NoneType, children: Span[Int, _]) -> Int:
        self.fold_calls += 1
        ref n = self.nodes[][node]
        if n.kind == 0:
            return n.val
        if n.kind == 1:
            return children[0]
        return children[0] + children[1]


@fieldwise_init
struct GpCount(Movable):
    var count: Int


struct GpMoveFold(GraphFoldHandler):
    comptime Node = Int
    comptime Result = GpCount

    def __init__(out self):
        pass

    def fold(mut self, node: Int, state: NoneType, children: Span[GpCount, _]) -> GpCount:
        var total = 1
        for i in range(len(children)):
            total += children[i].count
        return GpCount(total)


struct GpArenaStringFold[o: ImmOrigin](GraphFoldHandler):
    """Non-trivial String result to verify GraphScratch generation clear/grow/deinit safety."""
    comptime Node = Int
    comptime Result = String
    var nodes: Pointer[List[GpArenaNode], Self.o]

    def __init__(out self, ref[Self.o] nodes: List[GpArenaNode]):
        self.nodes = Pointer(to=nodes)

    def fold(mut self, node: Int, state: NoneType, children: Span[String, _]) -> String:
        ref n = self.nodes[][node]
        if n.kind == 0:
            return String("L", n.val)
        if n.kind == 1:
            return String("(", children[0], ")")
        return String("+", children[0].byte_length(), ":", children[1].byte_length())


struct GpArenaRaisingFold[o: ImmOrigin](GraphFoldHandler):
    comptime Node = Int
    comptime Result = Int
    comptime Error = GpErr
    var nodes: Pointer[List[GpArenaNode], Self.o]
    var fail_val: Int

    def __init__(out self, ref[Self.o] nodes: List[GpArenaNode], fail_val: Int):
        self.nodes = Pointer(to=nodes)
        self.fail_val = fail_val

    def fold(mut self, node: Int, state: NoneType, children: Span[Int, _]) raises GpErr -> Int:
        ref n = self.nodes[][node]
        if n.val == self.fail_val:
            raise GpErr(self.fail_val)
        if n.kind == 0:
            return n.val
        if n.kind == 1:
            return children[0]
        return children[0] + children[1]


struct GpStopOnValVisitor[o: ImmOrigin](GraphVisitor):
    comptime Node = Int
    var nodes: Pointer[List[GpArenaNode], Self.o]
    var target: Int
    var found: Bool
    var visits: Int

    def __init__(out self, ref[Self.o] nodes: List[GpArenaNode], target: Int):
        self.nodes = Pointer(to=nodes)
        self.target = target
        self.found = False
        self.visits = 0

    def visit(mut self, node: Int) -> Bool:
        self.visits += 1
        if self.nodes[][node].val == self.target:
            self.found = True
            return False
        return True

    def should_stop(self) -> Bool:
        return self.found


def test_graph_view_and_scratch() raises:
    # 1. Shared diamond DAG of height 25 (26 unique nodes, 2^25 paths)
    var nodes = List[GpArenaNode]()
    nodes.append(GpArenaNode(0, 1, 5, -1, -1))  # 0: leaf(5)
    for i in range(1, 26):
        nodes.append(GpArenaNode(2, 1, i, i - 1, i - 1))

    var gv = GpArenaGraph[origin_of(nodes)](nodes)
    var vscratch = GraphScratch[UInt8](64)
    var vis = GpArenaVisitor(nodes)
    dag_visit_memoized(gv, 25, vis, vscratch)
    assert_equal(vis.visited, 26)

    # Reuse scratch with keep_memo=True -> root already visited -> 0 visits!
    var vis2 = GpArenaVisitor(nodes)
    dag_visit_memoized(gv, 25, vis2, vscratch, keep_memo=True)
    assert_equal(vis2.visited, 0)

    # Reuse scratch with keep_memo=False (O(1) generation clear) -> visits 26 again!
    var vis3 = GpArenaVisitor(nodes)
    dag_visit_memoized(gv, 25, vis3, vscratch)
    assert_equal(vis3.visited, 26)

    # 2. Composite (state_key, node_key) memoization: same leaf 0 reached at depth 0 AND depth 1!
    var snodes = List[GpArenaNode]()
    snodes.append(GpArenaNode(0, 1, 3, -1, -1))    # 0: leaf(3)
    snodes.append(GpArenaNode(1, 1, 0, 0, -1))     # 1: binder(0) -> depth+1 => 3+10 = 13
    snodes.append(GpArenaNode(2, 1, 0, 0, 1))      # 2: app(0 at d=0 => 3, 1 at d=0 => 13) => 16
    snodes.append(GpArenaNode(2, 1, 0, 2, 1))      # 3: app(2 => 16, 1 => 13 cached!) => 29
    var sgv = GpArenaGraph[origin_of(snodes)](snodes)
    var move_fold = GpMoveFold()
    assert_equal(dag_fold(sgv, 3, move_fold).count, 7)
    var fscratch = GraphScratch[Int](64)
    var sf = GpArenaStatefulFold(snodes)
    assert_equal(dag_fold_memoized(sgv, 3, sf, UInt32(0), fscratch), 29)
    # Node 0 evaluated twice (depth 0 and depth 1), node 1 once, node 2 once, node 3 once -> 5 calls!
    assert_equal(sf.fold_calls, 5)
    # Unmemoized dag_fold produces the same value
    var sf2 = GpArenaStatefulFold(snodes)
    assert_equal(dag_fold(sgv, 3, sf2, UInt32(0)), 29)

    # 3. `enter` pruning on flag == 0 skips entire sub-DAG
    var pnodes = List[GpArenaNode]()
    pnodes.append(GpArenaNode(0, 0, 99, -1, -1))  # 0: pruned sub-DAG
    for i in range(1, 100):
        pnodes.append(GpArenaNode(2, 0, 0, i - 1, i - 1))  # 1..99: all flag=0
    pnodes.append(GpArenaNode(0, 1, 42, -1, -1))  # 100: live leaf
    pnodes.append(GpArenaNode(2, 1, 0, 99, 100))  # 101: app(pruned 99, live 100)
    var pgv = GpArenaGraph[origin_of(pnodes)](pnodes)
    var pf = GpArenaPruneFold(pnodes)
    assert_equal(dag_fold_memoized(pgv, 101, pf, fscratch), 42)
    assert_equal(pf.enter_calls, 3)  # 101, 99 (pruned!), 100
    assert_equal(pf.fold_calls, 2)   # 100, 101

    # 4. Fallible GraphView + infallible handler, and fallible GraphView + fallible handler
    var fgv = GpFailingArenaGraph(snodes, fail_node=1)
    var caught1 = 0
    try:
        var fvis = GpArenaVisitor(snodes)
        dag_visit(fgv, 3, fvis)
    except e:
        caught1 = e.code
    assert_equal(caught1, 404)

    var caught2 = 0
    try:
        var rh = GpArenaRaisingFold(snodes, fail_val=3)
        _ = dag_fold_memoized(fgv, 3, rh, fscratch)
    except e:
        caught2 = e.code
    assert_equal(caught2, 3)  # leaf 0 (val=3) reached before node 1!

    # 5. Non-trivial String memo values across grow + multiple O(1) clears + deep > 64 stack spillover
    var deep = List[GpArenaNode]()
    deep.append(GpArenaNode(0, 1, 7, -1, -1))
    for i in range(1, 250):
        deep.append(GpArenaNode(1, 1, 0, i - 1, -1))
    var dgv = GpArenaGraph[origin_of(deep)](deep)
    var sscratch = GraphScratch[String](64)  # forces _grow() from 64 -> 128 -> 256 -> 512!
    for _ in range(5):
        var sh = GpArenaStringFold(deep)
        var out = dag_fold_memoized(dgv, 249, sh, sscratch)
        assert_equal(out.byte_length(), 2 + 2 * 249)  # "L7" wrapped in 249 pairs of "()"

    # 6. len() & bytes_used() tracking across grow and clear
    var bscratch = GraphScratch[UInt8](64)
    assert_equal(len(bscratch), 0)
    assert_equal(bscratch.capacity(), 64)
    assert_equal(bscratch.bytes_used(), 64 * 21)
    assert_equal(len(sscratch), 250)
    assert_true(sscratch.bytes_used() > bscratch.bytes_used())
    sscratch.clear()
    assert_equal(len(sscratch), 0)

    # 7. GraphVisitor.should_stop() halts immediately without visiting remaining siblings
    var stop_vis = GpStopOnValVisitor(snodes, target=3)
    dag_visit_memoized(sgv, 3, stop_vis, bscratch)
    assert_true(stop_vis.found)
    assert_equal(stop_vis.visits, 3)  # root (3) -> child 0 (2) -> child 0 (0, val=3) -> stops before node 1!
    assert_equal(len(bscratch), 3)


@fieldwise_init
struct _MemoEntry(Copyable, Movable):
    var value: Int
    var drops: ArcPointer[Int]

    def __deinit__(deinit self):
        self.drops[] += 1


def test_memo_collisions() raises:
    var drops = ArcPointer(0)
    var table = _MemoTable[_MemoEntry]()
    var capacity = table._cap
    table.put(0, _MemoEntry(0, drops))
    # All keys start at the last slot, forcing wraparound.
    var key = 1
    var keys = List[Int]()
    while len(keys) < 46:
        if _memo_slot(key, table._shift) == capacity - 1:
            keys.append(key)
        key += 1
    for i in range(45):
        table.put(keys[i], _MemoEntry(i, drops))
    assert_false(Bool(table.get(keys[45])))
    assert_equal(table._cap, capacity)
    assert_equal(drops[], 0)
    # The ordinary table grows before probing, including on replacement.
    table.put(keys[44], _MemoEntry(100, drops))
    assert_equal(drops[], 1)
    assert_equal(table._len, 45)
    assert_equal(table._cap, 2 * capacity)
    for i in range(45):
        assert_equal(table.get(keys[i]).value().value, 100 if i == 44 else i)
    assert_equal(table.get(0).value().value, 0)
    _ = table^
    assert_equal(drops[], 1 + 46 + 46)  # Replaced entry, copies, stored entries.


def test_memo_replacement() raises:
    var table = _GenMemoTable[String]()
    # Fill a single probe chain right up to the growth threshold.
    var b = UInt64(0)
    while table._len < 45:
        if _gen_memo_slot(0, b, table._shift) == 0:
            assert_true(table.insert_if_absent(0, b, String(b)))
        b += 1
    var capacity = table._cap
    assert_false(table.insert_if_absent(0, 0, "ignored"))
    assert_equal(table.get(0, 0).value(), "0")
    table.put(0, 0, "changed")
    assert_equal(table.get(0, 0).value(), "changed")
    assert_equal(table._cap, capacity)
    assert_equal(table._len, 45)
    table.clear()
    assert_false(table.contains(0, 0))
    assert_true(table.insert_if_absent(0, 0, "fresh"))
    table._gen = UInt32.max
    table.clear()
    assert_false(table.contains(0, 0))
    assert_true(table.insert_if_absent(0, 0, "after reset"))


def main() raises:
    test_memo_collisions()
    test_memo_replacement()
    test_borrowed_visit_memoized_and_pruning()
    test_fold_enter_pruning_and_smallstack_spillover()
    test_graph_view_and_scratch()
