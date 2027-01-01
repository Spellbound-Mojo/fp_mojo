"""Comprehensive tests for Tracks A-E: Array children, DAG-safe eq/hash, native union Reclaimable,
GraphScratch & StatefulFoldHandler, LayeredInductive fp.match, OwnedNode + consuming fp.rewrite,
unique-ownership mut_visit/mut_rewrite/consume_fold, and mutually-recursive iterative teardown."""
from std.os import abort
from std.testing import assert_equal, assert_false, assert_true
import fp
from fp.adt import (
    BorrowVisitor,
    Cases,
    ChildHandle,
    Choice,
    ConsumableInductive,
    ConsumeFoldHandler,
    Data,
    FoldHandler,
    GraphFoldHandler,
    GraphScratch,
    GraphView,
    GraphVisitor,
    Identifiable,
    Indirect,
    InductiveUnion,
    LayeredInductive,
    MutChildHandle,
    MutInductiveUnion,
    MutRewriteHandler,
    MutVisitor,
    Node,
    Owned,
    OwnedChildHandle,
    OwnedNode,
    ReclaimQueue,
    Reclaimable,
    StatefulFoldHandler,
    SumView,
    Value,
    borrowed_visit,
    borrowed_visit_memoized,
    bottom_up_fold,
    bottom_up_fold_memoized,
    bottom_up_fold_memoized_mut,
    bottom_up_fold_mut,
    consume_fold,
    consume_fold_mut,
    dag_fold,
    dag_fold_memoized,
    dag_visit_memoized,
    freeze,
    mut_rewrite,
    mut_visit,
    stateful_fold,
    stateful_fold_memoized,
    stateful_fold_memoized_mut,
    stateful_fold_mut,
    structural_eq,
    structural_hash,
    to_owned,
)
from fp.data import Err, Ok, Result
from fp.matching import GuardedMove, Next, when_owned


# ----------------------------------------------------------------- shared drop tracker & move-only token

struct ExtDropToken(Movable, Deinitable):
    var id: Int
    var drops: Pointer[Int, MutUntrackedOrigin]

    def __init__(out self, id: Int, drops: Pointer[Int, MutUntrackedOrigin]):
        self.id = id
        self.drops = drops

    def __deinit__(deinit self):
        self.drops[] += 1


@fieldwise_init
struct ExtErr(Copyable, Movable, Equatable):
    var code: Int


# ----------------------------------------------------------------- Track A & C: Data with Array[R, N] + Node + OwnedNode

@fieldwise_init
struct ExtLit(Copyable, Equatable, Hashable):
    var value: Int


@fieldwise_init
struct ExtZero(Copyable, Equatable, Hashable):
    """Zero-sized constructor to exercise OwnedNode zero-sized cell handling."""
    pass


@fieldwise_init
struct ExtAdd[R: Value](Movable):
    var left: Self.R
    var right: Self.R


@fieldwise_init
struct ExtNeg[R: Value](Movable):
    var inner: Self.R


@fieldwise_init
struct ExtPairArr[R: Value](Movable):
    var kids: Array[Self.R, 2]


@fieldwise_init
struct ExtBlocks[R: Value](Movable):
    var first: List[Self.R]
    var second: List[Self.R]


@fieldwise_init
struct ExtOpt[R: Value](Movable):
    var item: Optional[Self.R]


struct ExtExprData(Data):
    comptime Layer[R: Value] = Cases[
        ExtLit, ExtZero, ExtAdd[R], ExtNeg[R], ExtPairArr[R], ExtBlocks[R], ExtOpt[R]
    ]


comptime ExtNode = Node[ExtExprData]
comptime ExtOwned = OwnedNode[ExtExprData]


# Move-only payload Data for consuming fp.rewrite and consume_fold
@fieldwise_init
struct ExtResLeaf(Movable):
    var value: Int
    var token: ExtDropToken

    def into_token(deinit self) -> ExtDropToken:
        return self.token^


@fieldwise_init
struct ExtResAdd[R: Value](Movable):
    var left: Self.R
    var right: Self.R
    var token: ExtDropToken

    def into_left(deinit self) -> Self.R:
        return self.left^

    def into_right(deinit self) -> Self.R:
        return self.right^

    def into_token(deinit self) -> ExtDropToken:
        return self.token^


@fieldwise_init
struct ExtResList[R: Value](Movable):
    var items: List[Self.R]
    var extra: Optional[Self.R]
    var pair: Array[Self.R, 2]
    var token: ExtDropToken

    def into_token(deinit self) -> ExtDropToken:
        return self.token^


struct ExtResData(Data):
    comptime Layer[R: Value] = Cases[ExtResLeaf, ExtResAdd[R], ExtResList[R]]


comptime ExtResOwned = OwnedNode[ExtResData]


# Custom Tier 2 LayeredInductive backed by Indirect[Self] with inline Cases.Subject
struct CustomLayered(LayeredInductive, Movable):
    comptime Of = ExtExprData
    comptime Cases = ExtExprData.Layer[Indirect[CustomLayered]]
    comptime Child = Indirect[CustomLayered]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


# ----------------------------------------------------------------- Track B: Native Mojo 1.3 union + Reclaimable

@fieldwise_init
struct NatLit(Copyable, Equatable, Hashable):
    var value: Int
    var drops: Pointer[Int, MutUntrackedOrigin]

    def __deinit__(deinit self):
        self.drops[] += 1


@fieldwise_init
struct NatWrap(Movable):
    var child: Owned[NatUnion]
    var drops: Pointer[Int, MutUntrackedOrigin]

    def __deinit__(deinit self):
        self.drops[] += 1


@fieldwise_init
struct NatPair(Movable):
    var kids: Array[Owned[NatUnion], 2]


union NatUnion(MutInductiveUnion, Reclaimable):
    case lit(NatLit)
    case wrap(NatWrap)
    case pair(NatPair)

    comptime Cases = Cases[NatLit, NatWrap, NatPair]
    comptime Child = Owned[Self]

    def tag(self) -> Int:
        match self:
            case .lit(_):
                return 0
            case .wrap(_):
                return 1
            case .pair(_):
                return 2

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        comptime if i == 0:
            match self:
                case .lit(ref v):
                    return Self.Cases.project_payload[i](self, v)
                case _:
                    abort()
        elif i == 1:
            match self:
                case .wrap(ref v):
                    return Self.Cases.project_payload[i](self, v)
                case _:
                    abort()
        else:
            match self:
                case .pair(ref v):
                    return Self.Cases.project_payload[i](self, v)
                case _:
                    abort()

    def get_mut[o: MutOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        comptime if i == 0:
            match self:
                case .lit(ref v):
                    return Self.Cases.project_payload_mut[o, i](v)
                case _:
                    abort()
        elif i == 1:
            match self:
                case .wrap(ref v):
                    return Self.Cases.project_payload_mut[o, i](v)
                case _:
                    abort()
        else:
            match self:
                case .pair(ref v):
                    return Self.Cases.project_payload_mut[o, i](v)
                case _:
                    abort()

    def reclaim_children(mut self, mut queue: ReclaimQueue):
        match self:
            case .lit(_):
                pass
            case .wrap(ref v):
                queue.reclaim(v)
            case .pair(ref v):
                queue.reclaim(v)


# ----------------------------------------------------------------- Track E: Mutually recursive Owned & native union teardown

struct MutRecExpr(Movable):
    var token: ExtDropToken
    var stmt: Optional[Owned[MutRecStmt]]
    var extras: List[Owned[MutRecStmt]]

    def __init__(
        out self,
        var token: ExtDropToken,
        var stmt: Optional[Owned[MutRecStmt]],
        var extras: List[Owned[MutRecStmt]],
    ):
        self.token = token^
        self.stmt = stmt^
        self.extras = extras^


struct MutRecStmt(Movable):
    var token: ExtDropToken
    var expr: Owned[MutRecExpr]

    def __init__(out self, var token: ExtDropToken, var expr: Owned[MutRecExpr]):
        self.token = token^
        self.expr = expr^


# Mutually recursive native unions with Reclaimable
@fieldwise_init
struct UExprLeaf(Movable):
    var token: ExtDropToken


@fieldwise_init
struct UExprBlock(Movable):
    var stmt: Owned[UStmt]
    var token: ExtDropToken


@fieldwise_init
struct UStmtStep(Movable):
    var expr: Owned[UExpr]
    var token: ExtDropToken


union UExpr(Reclaimable):
    case leaf(UExprLeaf)
    case block(UExprBlock)

    def reclaim_children(mut self, mut queue: ReclaimQueue):
        match self:
            case .leaf(_):
                pass
            case .block(ref v):
                queue.reclaim(v)


union UStmt(Reclaimable):
    case step(UStmtStep)

    def reclaim_children(mut self, mut queue: ReclaimQueue):
        match self:
            case .step(ref v):
                queue.reclaim(v)


# ----------------------------------------------------------------- Handlers & visitors

struct ExtSumFold(FoldHandler):
    comptime Result = Int
    var calls: Int

    def __init__(out self):
        self.calls = 0

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) -> Int:
        self.calls += 1
        comptime if C == ExtLit:
            return rebind[ExtLit](payload).value
        elif C == ExtZero:
            return 0
        elif C == ExtNeg[ExtNode] or C == ExtNeg[ExtOwned]:
            return -children[0]
        else:
            var acc = 0
            for i in range(len(children)):
                acc += children[i]
            return acc


struct NatSumFold(FoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) -> Int:
        comptime if C == NatLit:
            return rebind[NatLit](payload).value
        elif C == NatWrap:
            return children[0] + 1
        else:
            return children[0] + children[1]


struct StopAtLit(BorrowVisitor):
    var target: Int
    var visits: Int
    var found: Bool

    def __init__(out self, target: Int):
        self.target = target
        self.visits = 0
        self.found = False

    def visit[C: Value](mut self, ref payload: C):
        self.visits += 1
        comptime if C == ExtLit:
            if rebind[ExtLit](payload).value == self.target:
                self.found = True

    def should_stop(self) -> Bool:
        return self.found


struct DepthStatefulFold(StatefulFoldHandler):
    comptime Result = Int
    comptime State = Int
    var folds: Int

    def __init__(out self):
        self.folds = 0

    def state_key(self, state: Int) -> UInt64:
        return UInt64(state)

    def child_state[C: Value](self, ref payload: C, state: Int, index: Int) -> Int:
        comptime if C == ExtNeg[ExtNode]:
            return state + 1
        return state

    def fold[C: Value](mut self, ref payload: C, state: Int, children: Span[Int, _]) -> Int:
        self.folds += 1
        comptime if C == ExtLit:
            return rebind[ExtLit](payload).value + state * 10
        var total = 0
        for i in range(len(children)):
            total += children[i]
        return total


struct MutBumpLit(MutVisitor):
    var delta: Int
    var stop_after: Int
    var visited: Int

    def __init__(out self, delta: Int, stop_after: Int = 1_000_000):
        self.delta = delta
        self.stop_after = stop_after
        self.visited = 0

    def visit[C: Value](mut self, mut payload: C):
        self.visited += 1
        comptime if C == ExtLit:
            rebind[ExtLit](payload).value += self.delta

    def should_stop(self) -> Bool:
        return self.visited >= self.stop_after


struct MutFoldConsts(MutRewriteHandler):
    comptime Target = ExtOwned

    def __init__(out self):
        pass

    def rewrite[C: Value](mut self, mut payload: C) -> Optional[ExtOwned]:
        comptime if C == ExtNeg[ExtOwned]:
            ref neg = rebind[ExtNeg[ExtOwned]](payload)
            if neg.inner.isa[ExtLit]():
                var v = neg.inner[ExtLit].value
                return Optional(ExtOwned(ExtLit(-v)))
        elif C == ExtAdd[ExtOwned]:
            ref add = rebind[ExtAdd[ExtOwned]](payload)
            if add.left.isa[ExtLit]() and add.right.isa[ExtLit]():
                var s = add.left[ExtLit].value + add.right[ExtLit].value
                return Optional(ExtOwned(ExtLit(s)))
        elif C == ExtLit:
            rebind[ExtLit](payload).value *= 2
        return None


struct ConsumeMoveResult(Movable, Deinitable):
    var total: Int
    var tokens: List[ExtDropToken]

    def __init__(out self, total: Int, var tokens: List[ExtDropToken]):
        self.total = total
        self.tokens = tokens^


struct ConsumeExtract(ConsumeFoldHandler):
    comptime Result = ConsumeMoveResult
    comptime Error = ExtErr
    var fail_on: Int

    def __init__(out self, fail_on: Int = -1):
        self.fail_on = fail_on

    def fold[C: Value](
        mut self, var payload: C, var children: List[ConsumeMoveResult]
    ) raises ExtErr -> ConsumeMoveResult:
        var total = 0
        var tokens = List[ExtDropToken]()
        for _ in range(len(children)):
            var ch = children.pop()
            total += ch.total
            while ch.tokens:
                tokens.append(ch.tokens.pop())
        comptime if C == ExtResLeaf:
            var leaf = rebind_var[ExtResLeaf](payload^)
            if leaf.value == self.fail_on:
                raise ExtErr(leaf.value)
            total += leaf.value
            tokens.append(leaf^.into_token())
        elif C == ExtResAdd[ExtResOwned]:
            var add = rebind_var[ExtResAdd[ExtResOwned]](payload^)
            tokens.append(add^.into_token())
        elif C == ExtResList[ExtResOwned]:
            var lst = rebind_var[ExtResList[ExtResOwned]](payload^)
            tokens.append(lst^.into_token())
        return ConsumeMoveResult(total, tokens^)


# GraphView with error unwind test for dag_fold_memoized
struct UnwindGraph(GraphView):
    comptime Node = Int

    def __init__(out self):
        pass

    def node_key(self, node: Int) -> UInt64:
        return UInt64(node)

    def child_count(self, node: Int) -> Int:
        return 1 if node > 0 else 0

    def child(self, node: Int, index: Int) -> Int:
        return node - 1


struct UnwindFailFold(GraphFoldHandler):
    comptime Node = Int
    comptime Result = Int
    comptime Error = ExtErr
    var should_fail: Bool

    def __init__(out self, should_fail: Bool):
        self.should_fail = should_fail

    def fold(mut self, node: Int, state: NoneType, children: Span[Int, _]) raises ExtErr -> Int:
        if self.should_fail and node == 0:
            raise ExtErr(99)
        return 1 + (children[0] if len(children) > 0 else 0)


# ----------------------------------------------------------------- Tests

def test_track_a_array_and_dag_eq_hash() raises:
    # 1. Array[R, 2] on Node[F]
    var arr: Array[ExtNode, 2] = [ExtNode(ExtLit(10)), ExtNode(ExtLit(32))]
    var pair_node: ExtNode = ExtPairArr[ExtNode](arr^)
    assert_equal(bottom_up_fold(pair_node, ExtSumFold()), 42)
    var matched_arr = fp.match(
        pair_node,
        lambda (l: ExtLit) -> Int: l.value,
        lambda (z: ExtZero) -> Int: 0,
        lambda (a: ExtAdd[Int]) -> Int: a.left + a.right,
        lambda (n: ExtNeg[Int]) -> Int: -n.inner,
        lambda (p: ExtPairArr[Int]) -> Int: p.kids[0] + p.kids[1],
        lambda (b: ExtBlocks[Int]) -> Int: len(b.first) + len(b.second),
        lambda (o: ExtOpt[Int]) -> Int: o.item.or_else(0),
    )
    assert_equal(matched_arr, 42)

    # 2. Separately-built isomorphic 30-level doubled DAGs (2^30 paths, distinct pointers!)
    var dag_a: ExtNode = ExtLit(7)
    var dag_b: ExtNode = ExtLit(7)
    var dag_diff: ExtNode = ExtLit(8)
    for _ in range(30):
        dag_a = ExtAdd[ExtNode](dag_a, dag_a)
        dag_b = ExtAdd[ExtNode](dag_b, dag_b)
        dag_diff = ExtAdd[ExtNode](dag_diff, dag_diff)
    assert_true(structural_eq(dag_a, dag_b))
    assert_false(structural_eq(dag_a, dag_diff))
    assert_equal(structural_hash(dag_a), structural_hash(dag_b))
    assert_true(structural_hash(dag_a) != structural_hash(dag_diff))

    # 3. Topology invariance of structural_hash: shared DAG == unshared tree
    var shared_leaf: ExtNode = ExtLit(5)
    var shared_add: ExtNode = ExtAdd[ExtNode](shared_leaf, shared_leaf)
    var shared_top: ExtNode = ExtAdd[ExtNode](shared_add, shared_add)
    var unshared_top: ExtNode = ExtAdd[ExtNode](
        ExtAdd[ExtNode](ExtLit(5), ExtLit(5)),
        ExtAdd[ExtNode](ExtLit(5), ExtLit(5)),
    )
    assert_true(structural_eq(shared_top, unshared_top))
    assert_equal(structural_hash(shared_top), structural_hash(unshared_top))

    # 4. Shape sensitivity of structural_hash: Block([A], [B]) != Block([], [A, B])
    var b1: ExtNode = ExtBlocks[ExtNode]([ExtNode(ExtLit(1))], [ExtNode(ExtLit(2))])
    var b2: ExtNode = ExtBlocks[ExtNode](List[ExtNode](), [ExtNode(ExtLit(1)), ExtNode(ExtLit(2))])
    assert_false(structural_eq(b1, b2))
    assert_true(structural_hash(b1) != structural_hash(b2))

    # 5. Strict-tree memo elision on Node[F]
    var strict_h = ExtSumFold()
    assert_equal(bottom_up_fold_memoized_mut(unshared_top, strict_h), 20)
    assert_equal(strict_h.calls, 7)


def test_track_b_native_union_scratch_stateful_cycle() raises:
    # 1. Native Mojo 1.3 union with Reclaimable + 50,000-deep iterative teardown
    var drops = 0
    var dptr = Pointer(to=drops).unsafe_origin_cast[MutUntrackedOrigin]()
    var cur = NatUnion.lit(NatLit(1, dptr))
    comptime depth = 50_000
    for _ in range(depth):
        cur = NatUnion.wrap(NatWrap(Owned(cur^), dptr))
    assert_equal(bottom_up_fold(cur, NatSumFold()), depth + 1)
    var h = Owned(cur^)
    assert_equal(drops, 0)
    _ = h^
    assert_equal(drops, depth + 1)

    # Native union with Array[Owned[NatUnion], 2]
    var drops2 = 0
    var dptr2 = Pointer(to=drops2).unsafe_origin_cast[MutUntrackedOrigin]()
    var arr_u: Array[Owned[NatUnion], 2] = [
        Owned(NatUnion.lit(NatLit(19, dptr2))),
        Owned(NatUnion.lit(NatLit(23, dptr2))),
    ]
    var pair_u = NatUnion.pair(NatPair(arr_u^))
    assert_equal(bottom_up_fold(pair_u, NatSumFold()), 42)
    _ = pair_u^
    assert_equal(drops2, 2)

    # 2. BorrowVisitor.should_stop()
    var tree: ExtNode = ExtAdd[ExtNode](
        ExtAdd[ExtNode](ExtLit(1), ExtLit(2)),
        ExtAdd[ExtNode](ExtLit(3), ExtLit(4)),
    )
    var stop_vis = StopAtLit(2)
    borrowed_visit(tree, stop_vis)
    assert_true(stop_vis.found)
    assert_equal(stop_vis.visits, 4)  # root Add, left Add, Lit(1), Lit(2) — stopped before right Add

    # 3. GraphScratch + keep_memo on borrowed_visit_memoized and bottom_up_fold_memoized_mut
    var shared_leaf: ExtNode = ExtLit(3)
    var shared_sub: ExtNode = ExtAdd[ExtNode](shared_leaf, shared_leaf)
    var root1: ExtNode = ExtAdd[ExtNode](shared_sub, shared_sub)
    var root2: ExtNode = ExtAdd[ExtNode](shared_sub, ExtLit(10))

    var vscratch = GraphScratch[UInt8](64)
    var v1 = StopAtLit(999)
    borrowed_visit_memoized(root1, v1, vscratch)
    assert_equal(v1.visits, 3)  # root1, shared_sub, shared_leaf
    var v2 = StopAtLit(999)
    borrowed_visit_memoized(root1, v2, vscratch, keep_memo=True)
    assert_equal(v2.visits, 0)  # root1 already cached!
    var v3 = StopAtLit(999)
    borrowed_visit_memoized(root2, v3, vscratch, keep_memo=True)
    assert_equal(v3.visits, 2)  # only root2 + Lit(10); shared_sub skipped!

    var fscratch = GraphScratch[Int](64)
    var f1 = ExtSumFold()
    assert_equal(bottom_up_fold_memoized_mut(root1, f1, fscratch), 12)
    assert_equal(f1.calls, 3)
    var f2 = ExtSumFold()
    assert_equal(bottom_up_fold_memoized_mut(root2, f2, fscratch, keep_memo=True), 16)
    assert_equal(f2.calls, 2)  # reused cached shared_sub = 6!

    # 4. StatefulFoldHandler with 2-word (state_key, identity) memoization
    var leaf3: ExtNode = ExtLit(3)
    var neg_leaf: ExtNode = ExtNeg[ExtNode](leaf3)
    var dag_root: ExtNode = ExtAdd[ExtNode](
        ExtAdd[ExtNode](leaf3, neg_leaf),
        neg_leaf,
    )
    # leaf3 at depth 0 -> 3; neg_leaf (depth 1 -> 13) shared twice! Total = 3 + 13 + 13 = 29
    var sf_plain = DepthStatefulFold()
    assert_equal(stateful_fold_mut(dag_root, sf_plain, 0), 29)
    assert_equal(sf_plain.folds, 7)

    var sf_memo = DepthStatefulFold()
    var sscratch = GraphScratch[Int](64)
    assert_equal(stateful_fold_memoized_mut(dag_root, sf_memo, 0, sscratch), 29)
    assert_equal(sf_memo.folds, 5)  # leaf3@0, leaf3@1, neg@0, inner_add@0, root@0

    # 5. dag_fold_memoized error unwind clears visiting markers cleanly
    var ug = UnwindGraph()
    var uscratch = GraphScratch[Int](64)
    var failed_handler = UnwindFailFold(True)
    var caught = False
    try:
        _ = dag_fold_memoized(ug, 3, failed_handler, uscratch)
    except e:
        caught = (e.code == 99)
    assert_true(caught)
    var ok_handler = UnwindFailFold(False)
    var ok_val = -1
    try:
        ok_val = dag_fold_memoized(ug, 3, ok_handler, uscratch, keep_memo=True)
    except _:
        assert_false(True)
    assert_equal(ok_val, 4)


def test_track_c_layered_match_owned_node_and_rewrite() raises:
    # 1. OwnedNode[F]: zero-sized constructor, Array, List, Optional, fp.match (folded + guarded + context)
    var zero_node: ExtOwned = ExtZero()
    assert_true(zero_node.isa[ExtZero]())
    var arr_owned: Array[ExtOwned, 2] = [ExtOwned(ExtLit(15)), ExtOwned(ExtLit(27))]
    var expr: ExtOwned = ExtAdd[ExtOwned](
        ExtPairArr[ExtOwned](arr_owned^),
        ExtNeg[ExtOwned](ExtLit(2)),
    )
    assert_equal(bottom_up_fold(expr, ExtSumFold()), 40)
    var matched = fp.match(
        expr,
        lambda (l: ExtLit, scale: Int) -> Int: l.value * scale,
        lambda (z: ExtZero, scale: Int) -> Int: 0,
        lambda (a: ExtAdd[Int], scale: Int) -> Int: a.left + a.right,
        lambda (n: ExtNeg[Int], scale: Int) -> Int: -n.inner,
        lambda (p: ExtPairArr[Int], scale: Int) -> Int: p.kids[0] + p.kids[1],
        lambda (b: ExtBlocks[Int], scale: Int) -> Int: 0,
        lambda (o: ExtOpt[Int], scale: Int) -> Int: o.item.or_else(0),
        context=2,
    )
    assert_equal(matched, 80)

    # 2. Custom user-defined LayeredInductive (Indirect-backed) in recursive fp.match with DAG sharing!
    var c_cur = CustomLayered(ExtLit(1))
    for _ in range(25):
        var h = Indirect(c_cur^)
        c_cur = CustomLayered(ExtAdd[Indirect[CustomLayered]](h, h))
    var c_eval = fp.match(
        c_cur,
        lambda (l: ExtLit) -> Int: l.value,
        lambda (z: ExtZero) -> Int: 0,
        lambda (a: ExtAdd[Int]) -> Int: a.left + a.right,
        lambda (n: ExtNeg[Int]) -> Int: -n.inner,
        lambda (p: ExtPairArr[Int]) -> Int: p.kids[0] + p.kids[1],
        lambda (b: ExtBlocks[Int]) -> Int: 0,
        lambda (o: ExtOpt[Int]) -> Int: o.item.or_else(0),
    )
    assert_equal(c_eval, 1 << 25)

    # 3. Consuming fp.rewrite on OwnedNode[F] with when_owned guards & move-only payloads!
    var drops = 0
    var dptr = Pointer(to=drops).unsafe_origin_cast[MutUntrackedOrigin]()
    var rtree: ExtResOwned = ExtResAdd[ExtResOwned](
        ExtResLeaf(0, ExtDropToken(1, dptr)),
        ExtResAdd[ExtResOwned](
            ExtResLeaf(42, ExtDropToken(2, dptr)),
            ExtResLeaf(0, ExtDropToken(3, dptr)),
            ExtDropToken(4, dptr),
        ),
        ExtDropToken(5, dptr),
    )
    var simplified = fp.rewrite(
        rtree^,
        when_owned[
            lambda (a: ExtResAdd[ExtResOwned]): a.left.isa[ExtResLeaf]() and a.left[ExtResLeaf].value == 0,
            lambda (var a: ExtResAdd[ExtResOwned]) -> ExtResOwned: a^.into_right(),
        ],
        when_owned[
            lambda (a: ExtResAdd[ExtResOwned]): a.right.isa[ExtResLeaf]() and a.right[ExtResLeaf].value == 0,
            lambda (var a: ExtResAdd[ExtResOwned]) -> ExtResOwned: a^.into_left(),
        ],
    )
    # 4 tokens dropped during simplification (1, 3, 4, 5); only token 2 survives inside simplified!
    assert_equal(drops, 4)
    assert_true(simplified.isa[ExtResLeaf]())
    assert_equal(simplified[ExtResLeaf].value, 42)
    _ = simplified^
    assert_equal(drops, 5)

    # 4. Deep 30,000-node OwnedNode chain teardown + consuming rewrite
    var deep_drops = 0
    var ddptr = Pointer(to=deep_drops).unsafe_origin_cast[MutUntrackedOrigin]()
    var deep: ExtResOwned = ExtResLeaf(1, ExtDropToken(0, ddptr))
    comptime deep_n = 30_000
    for i in range(1, deep_n + 1):
        deep = ExtResAdd[ExtResOwned](
            ExtResLeaf(0, ExtDropToken(i * 2 - 1, ddptr)),
            deep^,
            ExtDropToken(i * 2, ddptr),
        )
    var collapsed = fp.rewrite(
        deep^,
        when_owned[
            lambda (a: ExtResAdd[ExtResOwned]): a.left.isa[ExtResLeaf]() and a.left[ExtResLeaf].value == 0,
            lambda (var a: ExtResAdd[ExtResOwned]) -> ExtResOwned: a^.into_right(),
        ],
    )
    assert_true(collapsed.isa[ExtResLeaf]())
    assert_equal(collapsed[ExtResLeaf].value, 1)
    assert_equal(deep_drops, deep_n * 2)
    _ = collapsed^
    assert_equal(deep_drops, deep_n * 2 + 1)


def test_track_d_unique_ownership_algorithms() raises:
    # 1. Owned.deref_mut
    var box = Owned(ExtLit(10))
    box.deref_mut().value = 99
    assert_equal(box.deref().value, 99)

    # 2. mut_visit with should_stop
    var t: ExtOwned = ExtAdd[ExtOwned](
        ExtAdd[ExtOwned](ExtLit(1), ExtLit(2)),
        ExtLit(3),
    )
    var mv = MutBumpLit(10)
    mut_visit(t, mv)
    assert_equal(bottom_up_fold(t, ExtSumFold()), 36)  # 11 + 12 + 13

    # 3. mut_rewrite (in-place mutation returning None + whole-node replacement returning Optional)
    var rw_tree: ExtOwned = ExtAdd[ExtOwned](
        ExtNeg[ExtOwned](ExtLit(5)),
        ExtLit(20),
    )
    var rw_h = MutFoldConsts()
    # Bottom-up: Lit(5)->10, Neg(10)->Lit(-10), Lit(20)->40, Add(-10, 40)->Lit(30)
    mut_rewrite(rw_tree, rw_h)
    assert_true(rw_tree.isa[ExtLit]())
    assert_equal(rw_tree[ExtLit].value, 30)

    # 4. consume_fold moving move-only tokens out + verifying exact drop count on success and error unwind!
    var drops = 0
    var dptr = Pointer(to=drops).unsafe_origin_cast[MutUntrackedOrigin]()
    var pair_kids: Array[ExtResOwned, 2] = [
        ExtResOwned(ExtResLeaf(10, ExtDropToken(1, dptr))),
        ExtResOwned(ExtResLeaf(20, ExtDropToken(2, dptr))),
    ]
    var rtree: ExtResOwned = ExtResList[ExtResOwned](
        [ExtResOwned(ExtResLeaf(5, ExtDropToken(3, dptr)))],
        Optional(ExtResOwned(ExtResLeaf(7, ExtDropToken(4, dptr)))),
        pair_kids^,
        ExtDropToken(5, dptr),
    )
    var total_got = -1
    var token_count = -1
    var drops_before_free = -1
    try:
        var res = consume_fold(rtree^, ConsumeExtract())
        total_got = res.total
        token_count = len(res.tokens)
        drops_before_free = drops
        _ = res^
    except _:
        assert_false(True)
    assert_equal(drops_before_free, 0)  # all 5 move-only tokens moved into res without dropping!
    assert_equal(total_got, 42)
    assert_equal(token_count, 5)
    assert_equal(drops, 5)

    # Error unwind during consume_fold: zero leaks, exact drops!
    var err_drops = 0
    var edptr = Pointer(to=err_drops).unsafe_origin_cast[MutUntrackedOrigin]()
    var err_tree: ExtResOwned = ExtResAdd[ExtResOwned](
        ExtResLeaf(1, ExtDropToken(1, edptr)),
        ExtResAdd[ExtResOwned](
            ExtResLeaf(77, ExtDropToken(2, edptr)),
            ExtResLeaf(3, ExtDropToken(3, edptr)),
            ExtDropToken(4, edptr),
        ),
        ExtDropToken(5, edptr),
    )
    var caught_code = 0
    var eh = ConsumeExtract(fail_on=77)
    try:
        _ = consume_fold_mut(err_tree^, eh)
    except e:
        caught_code = e.code
    assert_equal(caught_code, 77)
    assert_equal(err_drops, 5)  # all 5 tokens cleanly destroyed on unwind!


def test_track_e_mutually_recursive_teardown() raises:
    # 1. 50,000-deep alternating Owned[MutRecExpr] <-> Owned[MutRecStmt] (100,001 nodes!)
    var drops = 0
    var dptr = Pointer(to=drops).unsafe_origin_cast[MutUntrackedOrigin]()
    var cur = Owned(MutRecExpr(ExtDropToken(0, dptr), None, List[Owned[MutRecStmt]]()))
    comptime pairs = 50_000
    for i in range(1, pairs + 1):
        var s = Owned(MutRecStmt(ExtDropToken(i * 2 - 1, dptr), cur^))
        cur = Owned(MutRecExpr(ExtDropToken(i * 2, dptr), Optional(s^), List[Owned[MutRecStmt]]()))
    assert_equal(drops, 0)
    _ = cur^
    assert_equal(drops, pairs * 2 + 1)

    # 2. 20,000-deep alternating native Mojo 1.3 union UExpr <-> UStmt (40,001 nodes!)
    var udrops = 0
    var udptr = Pointer(to=udrops).unsafe_origin_cast[MutUntrackedOrigin]()
    var ucur = Owned(UExpr.leaf(UExprLeaf(ExtDropToken(0, udptr))))
    comptime upairs = 20_000
    for i in range(1, upairs + 1):
        var us = Owned(UStmt.step(UStmtStep(ucur^, ExtDropToken(i * 2 - 1, udptr))))
        ucur = Owned(UExpr.block(UExprBlock(us^, ExtDropToken(i * 2, udptr))))
    assert_equal(udrops, 0)
    _ = ucur^
    assert_equal(udrops, upairs * 2 + 1)


# ----------------------------------------------------------------- Pass 2 fixtures & edge-case tests

# Bug #1: field-0 List[Child] order in consume_fold
struct ConsumeOrderFold(ConsumeFoldHandler):
    comptime Result = List[Int]

    def __init__(out self):
        pass

    def fold[C: Value](mut self, var payload: C, var children: List[List[Int]]) -> List[Int]:
        comptime if C == ExtLit:
            return [rebind_var[ExtLit](payload^).value]
        var out = List[Int]()
        for i in range(len(children)):
            for j in range(len(children[i])):
                out.append(children[i][j])
        return out^


# Bug #2: plain struct holding an inline SumView field (with Cases.Subject)
@fieldwise_init
struct InlineLeaf(Movable):
    var token: ExtDropToken


@fieldwise_init
struct InlineWrap(Movable):
    var child: Owned[OuterInlineSum]
    var token: ExtDropToken


struct InnerInlineSum(InductiveUnion, Movable):
    comptime Cases = Cases[InlineLeaf, InlineWrap]
    comptime Child = Owned[OuterInlineSum]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


@fieldwise_init
struct OuterInlineSum(Movable):
    var label: Int
    var body: InnerInlineSum


# Bug #4: phantom-typed struct + non-owning Pointer + List[Pointer] in InductiveUnion
@fieldwise_init
struct PhantomMeta[T: AnyType](Copyable, Equatable):
    var tag_id: Int


@fieldwise_init
struct MetaLeaf(Movable):
    var value: Int
    var phantom: PhantomMeta[Owned[MetaInd]]
    var back_ref: Optional[Pointer[Owned[MetaInd], ImmUntrackedOrigin]]
    var notes: List[Pointer[Owned[MetaInd], ImmUntrackedOrigin]]


@fieldwise_init
struct MetaWrap(Movable):
    var child: Owned[MetaInd]
    var phantom: PhantomMeta[Owned[MetaInd]]


struct MetaInd(InductiveUnion, Movable):
    comptime Cases = Cases[MetaLeaf, MetaWrap]
    comptime Child = Owned[MetaInd]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


struct MetaSumFold(FoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) -> Int:
        comptime if C == MetaLeaf:
            ref lf = rebind[MetaLeaf](payload)
            return lf.value + lf.phantom.tag_id
        else:
            ref wr = rebind[MetaWrap](payload)
            return children[0] + wr.phantom.tag_id


# 17-constructor OwnedNode (_OwnedTaggedCellOf)
@fieldwise_init
struct B0(Copyable):
    var v: Int


@fieldwise_init
struct B1(Copyable):
    var v: Int


@fieldwise_init
struct B2(Copyable):
    var v: Int


@fieldwise_init
struct B3(Copyable):
    var v: Int


@fieldwise_init
struct B4(Copyable):
    var v: Int


@fieldwise_init
struct B5(Copyable):
    var v: Int


@fieldwise_init
struct B6(Copyable):
    var v: Int


@fieldwise_init
struct B7(Copyable):
    var v: Int


@fieldwise_init
struct B8(Copyable):
    var v: Int


@fieldwise_init
struct B9(Copyable):
    var v: Int


@fieldwise_init
struct B10(Copyable):
    var v: Int


@fieldwise_init
struct B11(Copyable):
    var v: Int


@fieldwise_init
struct B12(Copyable):
    var v: Int


@fieldwise_init
struct B13(Copyable):
    var v: Int


@fieldwise_init
struct B14(Copyable):
    var v: Int


@fieldwise_init
struct B15(Copyable):
    var v: Int


@fieldwise_init
struct B16[R: Value](Movable):
    var inner: Self.R


struct Big17Data(Data):
    comptime Layer[R: Value] = Cases[
        B0, B1, B2, B3, B4, B5, B6, B7, B8, B9, B10, B11, B12, B13, B14, B15, B16[R]
    ]


comptime Big17Owned = OwnedNode[Big17Data]


struct Big17Fold(FoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) -> Int:
        comptime if C == B16[Big17Owned]:
            return children[0] + 1
        elif C == B0:
            return rebind[B0](payload).v
        elif C == B15:
            return rebind[B15](payload).v
        return 0


# Array[R, 0] Data
@fieldwise_init
struct ZeroArrLit(Copyable, Equatable, Hashable):
    var value: Int


@fieldwise_init
struct ZeroArrNode[R: Value](Movable):
    var empty_kids: Array[Self.R, 0]
    var weight: Int


struct ZeroArrData(Data):
    comptime Layer[R: Value] = Cases[ZeroArrLit, ZeroArrNode[R]]


comptime ZeroArrShared = Node[ZeroArrData]
comptime ZeroArrOwned = OwnedNode[ZeroArrData]


struct ZeroArrFold(FoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) -> Int:
        comptime if C == ZeroArrLit:
            return rebind[ZeroArrLit](payload).value
        elif C == ZeroArrNode[ZeroArrShared]:
            return rebind[ZeroArrNode[ZeroArrShared]](payload).weight
        else:
            return rebind[ZeroArrNode[ZeroArrOwned]](payload).weight


# Custom Owned[Self] MutInductiveUnion + ConsumableInductive
@fieldwise_init
struct CustLit(Movable):
    var value: Int
    var token: ExtDropToken

    def into_token(deinit self) -> ExtDropToken:
        return self.token^


@fieldwise_init
struct CustSeq(Movable):
    var items: List[Owned[CustOwnedSum]]
    var bonus: Int
    var token: ExtDropToken

    def into_token(deinit self) -> ExtDropToken:
        return self.token^


struct CustOwnedSum(MutInductiveUnion, ConsumableInductive, Movable):
    comptime Cases = Cases[CustLit, CustSeq]
    comptime Child = Owned[CustOwnedSum]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)

    def get_mut[o: MutOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project_mut[i](self)

    def take_case[i: Int](deinit self) -> Self.Cases.Case[i]:
        return Self.Cases.take[i](self._value^)


struct CustMutBump(MutVisitor):
    var delta: Int

    def __init__(out self, delta: Int):
        self.delta = delta

    def visit[C: Value](mut self, mut payload: C):
        comptime if C == CustLit:
            rebind[CustLit](payload).value += self.delta
        elif C == CustSeq:
            rebind[CustSeq](payload).bonus += self.delta


struct CustMutRw(MutRewriteHandler):
    comptime Target = CustOwnedSum
    var dptr: Pointer[Int, MutUntrackedOrigin]

    def __init__(out self, dptr: Pointer[Int, MutUntrackedOrigin]):
        self.dptr = dptr

    def rewrite[C: Value](mut self, mut payload: C) -> Optional[CustOwnedSum]:
        comptime if C == CustSeq:
            ref seq = rebind[CustSeq](payload)
            var s = seq.bonus
            for i in range(len(seq.items)):
                if seq.items[i].deref().tag() == 0:
                    s += seq.items[i].deref().get[0]().value
            return Optional(CustOwnedSum(CustLit(s, ExtDropToken(999, self.dptr))))
        return None


struct CustConsumeFold(ConsumeFoldHandler):
    comptime Result = List[Int]

    def __init__(out self):
        pass

    def fold[C: Value](mut self, var payload: C, var children: List[List[Int]]) -> List[Int]:
        comptime if C == CustLit:
            var lf = rebind_var[CustLit](payload^)
            var v = lf.value
            _ = lf^
            return [v]
        else:
            var sq = rebind_var[CustSeq](payload^)
            var out = List[Int]()
            for i in range(len(children)):
                for j in range(len(children[i])):
                    out.append(children[i][j])
            out.append(sq.bonus)
            _ = sq^
            return out^


struct NatMutBump(MutVisitor):
    var delta: Int

    def __init__(out self, delta: Int):
        self.delta = delta

    def visit[C: Value](mut self, mut payload: C):
        comptime if C == NatLit:
            rebind[NatLit](payload).value += self.delta


# Error-raising MutRewriteHandler over List[OwnedNode[F]]
struct FailingListMutRw(MutRewriteHandler):
    comptime Target = ExtOwned
    comptime Error = ExtErr
    var fail_on: Int

    def __init__(out self, fail_on: Int):
        self.fail_on = fail_on

    def rewrite[C: Value](mut self, mut payload: C) raises ExtErr -> Optional[ExtOwned]:
        comptime if C == ExtLit:
            ref lit = rebind[ExtLit](payload)
            if lit.value == self.fail_on:
                raise ExtErr(lit.value)
            lit.value += 100
        elif C == ExtBlocks[ExtOwned]:
            ref blk = rebind[ExtBlocks[ExtOwned]](payload)
            var total = 0
            for i in range(len(blk.first)):
                if blk.first[i].isa[ExtLit]():
                    total += blk.first[i][ExtLit].value
            for i in range(len(blk.second)):
                if blk.second[i].isa[ExtLit]():
                    total += blk.second[i][ExtLit].value
            return Optional(ExtOwned(ExtLit(total)))
        return None


def _raise_on_neg(var a: ExtResAdd[ExtResOwned]) raises ExtErr -> ExtResOwned:
    if a.left.isa[ExtResLeaf]() and a.left[ExtResLeaf].value < 0:
        raise ExtErr(55)
    return ExtResOwned(a^)


def _guard_is_even(l: ExtLit) -> Bool:
    return l.value % 2 == 0


def _match_even(l: ExtLit) raises ExtErr -> Int:
    if l.value == 88:
        raise ExtErr(88)
    return l.value * 10


def _match_odd(l: ExtLit) raises ExtErr -> Int:
    return l.value + 1


struct _ExtResSumFold(FoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) -> Int:
        comptime if C == ExtResLeaf:
            return rebind[ExtResLeaf](payload).value
        var total = 0
        for i in range(len(children)):
            total += children[i]
        return total


def _ext_res_sum_fold(root: Node[ExtResData]) -> Int:
    return bottom_up_fold(root, _ExtResSumFold())


def test_pass2_bugs_and_edge_cases() raises:
    # 1. Bug #1: field-0 List[Child] ordering in consume_fold ([1, 2, 3], NOT [3, 2, 1])
    var seq_owned: ExtOwned = ExtBlocks[ExtOwned](
        [ExtOwned(ExtLit(1)), ExtOwned(ExtLit(2)), ExtOwned(ExtLit(3))],
        [ExtOwned(ExtLit(4)), ExtOwned(ExtLit(5))],
    )
    var order = consume_fold(seq_owned^, ConsumeOrderFold())
    assert_equal(len(order), 5)
    assert_equal(order[0], 1)
    assert_equal(order[1], 2)
    assert_equal(order[2], 3)
    assert_equal(order[3], 4)
    assert_equal(order[4], 5)

    # 2. Bug #2: 50,000-deep Owned[OuterInlineSum] holding an inline SumView field
    var inline_drops = 0
    var idptr = Pointer(to=inline_drops).unsafe_origin_cast[MutUntrackedOrigin]()
    var inline_cur = Owned(OuterInlineSum(0, InnerInlineSum(InlineLeaf(ExtDropToken(0, idptr)))))
    comptime inline_depth = 50_000
    for i in range(1, inline_depth + 1):
        inline_cur = Owned(OuterInlineSum(i, InnerInlineSum(InlineWrap(inline_cur^, ExtDropToken(i, idptr)))))
    assert_equal(inline_drops, 0)
    _ = inline_cur^
    assert_equal(inline_drops, inline_depth + 1)

    # 3. Bug #4: Phantom-typed struct + non-owning Pointer + List[Pointer] in InductiveUnion
    var meta_leaf = MetaInd(
        MetaLeaf(10, PhantomMeta[Owned[MetaInd]](5), None, List[Pointer[Owned[MetaInd], ImmUntrackedOrigin]]())
    )
    var meta_root = MetaInd(MetaWrap(Owned(meta_leaf^), PhantomMeta[Owned[MetaInd]](7)))
    assert_equal(bottom_up_fold(meta_root, MetaSumFold()), 22)

    # 4. 17-constructor OwnedNode (_OwnedTaggedCellOf path) + 2,000-deep teardown
    var big_leaf: Big17Owned = B15(42)
    assert_equal(big_leaf.tag(), 15)
    assert_true(big_leaf.isa[B15]())
    assert_equal(big_leaf[B15].v, 42)
    var big_chain: Big17Owned = B0(7)
    for _ in range(2_000):
        big_chain = B16[Big17Owned](big_chain^)
    assert_equal(big_chain.tag(), 16)
    assert_equal(bottom_up_fold(big_chain, Big17Fold()), 2_007)
    var unwrapped_leaf = big_leaf^.unwrap[B15]()
    assert_equal(unwrapped_leaf.v, 42)
    _ = big_chain^

    # 5. Array[R, 0] on Node[F] & OwnedNode[F]: fp.match, bottom_up_fold, eq, hash, freeze, to_owned
    var za_shared: ZeroArrShared = ZeroArrNode[ZeroArrShared](Array[ZeroArrShared, 0](uninitialized=True), 33)
    var za_owned: ZeroArrOwned = ZeroArrNode[ZeroArrOwned](Array[ZeroArrOwned, 0](uninitialized=True), 33)
    assert_equal(bottom_up_fold(za_shared, ZeroArrFold()), 33)
    assert_equal(bottom_up_fold(za_owned, ZeroArrFold()), 33)
    var za_matched = fp.match(
        za_shared,
        lambda (l: ZeroArrLit) -> Int: l.value,
        lambda (n: ZeroArrNode[Int]) -> Int: n.weight + len(n.empty_kids),
    )
    assert_equal(za_matched, 33)
    var za_owned_matched = fp.match(
        za_owned,
        lambda (l: ZeroArrLit) -> Int: l.value,
        lambda (n: ZeroArrNode[Int]) -> Int: n.weight + len(n.empty_kids),
    )
    assert_equal(za_owned_matched, 33)
    var za_unfolded = to_owned(za_shared)
    assert_true(structural_eq(za_owned, za_unfolded))
    assert_equal(structural_hash(za_shared), structural_hash(za_unfolded))
    var za_refrozen = freeze(za_unfolded^)
    assert_true(structural_eq(za_shared, za_refrozen))
    assert_equal(structural_hash(za_shared), structural_hash(za_refrozen))

    # 6. Custom Owned[Self] MutInductiveUnion + ConsumableInductive + NatUnion project_payload_mut
    var cdrops = 0
    var cdptr = Pointer(to=cdrops).unsafe_origin_cast[MutUntrackedOrigin]()
    var ctree = CustOwnedSum(
        CustSeq(
            [
                Owned(CustOwnedSum(CustLit(1, ExtDropToken(1, cdptr)))),
                Owned(CustOwnedSum(CustLit(2, ExtDropToken(2, cdptr)))),
                Owned(CustOwnedSum(CustLit(3, ExtDropToken(3, cdptr)))),
            ],
            10,
            ExtDropToken(4, cdptr),
        )
    )
    var cvis = CustMutBump(10)
    mut_visit(ctree, cvis)  # lits: 11, 12, 13; bonus: 20
    var corder = consume_fold(ctree^, CustConsumeFold())
    assert_equal(len(corder), 4)
    assert_equal(corder[0], 11)
    assert_equal(corder[1], 12)
    assert_equal(corder[2], 13)
    assert_equal(corder[3], 20)
    assert_equal(cdrops, 4)

    # mut_rewrite on custom Owned[Self] sum
    var cdrops2 = 0
    var cdptr2 = Pointer(to=cdrops2).unsafe_origin_cast[MutUntrackedOrigin]()
    var ctree2 = CustOwnedSum(
        CustSeq(
            [
                Owned(CustOwnedSum(CustLit(4, ExtDropToken(1, cdptr2)))),
                Owned(CustOwnedSum(CustLit(5, ExtDropToken(2, cdptr2)))),
            ],
            1,
            ExtDropToken(3, cdptr2),
        )
    )
    var crw = CustMutRw(cdptr2)
    mut_rewrite(ctree2, crw)
    assert_equal(ctree2.tag(), 0)
    assert_equal(ctree2.get[0]().value, 10)
    assert_equal(cdrops2, 3)  # old seq + 2 child lits dropped when replaced
    _ = ctree2^
    assert_equal(cdrops2, 4)

    # Cases.project_payload_mut on native union NatUnion via mut_visit
    var ndrops = 0
    var ndptr = Pointer(to=ndrops).unsafe_origin_cast[MutUntrackedOrigin]()
    var nu = NatUnion.wrap(NatWrap(Owned(NatUnion.lit(NatLit(5, ndptr))), ndptr))
    var nvis = NatMutBump(100)
    mut_visit(nu, nvis)
    assert_equal(bottom_up_fold(nu, NatSumFold()), 106)
    _ = nu^
    assert_equal(ndrops, 2)

    # 7. freeze (moving move-only ExtDropToken payloads into Node[F]) & to_owned round-trip
    var fdrops = 0
    var fdptr = Pointer(to=fdrops).unsafe_origin_cast[MutUntrackedOrigin]()
    var fpair: Array[ExtResOwned, 2] = [
        ExtResOwned(ExtResLeaf(10, ExtDropToken(1, fdptr))),
        ExtResOwned(ExtResLeaf(20, ExtDropToken(2, fdptr))),
    ]
    var ftree: ExtResOwned = ExtResList[ExtResOwned](
        [
            ExtResOwned(ExtResLeaf(1, ExtDropToken(3, fdptr))),
            ExtResOwned(ExtResLeaf(2, ExtDropToken(4, fdptr))),
        ],
        Optional(ExtResOwned(ExtResLeaf(9, ExtDropToken(5, fdptr)))),
        fpair^,
        ExtDropToken(6, fdptr),
    )
    var frozen: Node[ExtResData] = freeze(ftree^)
    assert_equal(fdrops, 0)  # zero copies, zero drops during freeze!
    assert_equal(_ext_res_sum_fold(frozen), 42)
    var shared_copy = frozen
    _ = frozen^
    assert_equal(fdrops, 0)  # still alive via shared_copy
    _ = shared_copy^
    assert_equal(fdrops, 6)

    # to_owned unfolding a shared DAG with all container shapes
    var sh_leaf: ExtNode = ExtLit(3)
    var sh_pair: ExtNode = ExtPairArr[ExtNode]([sh_leaf, sh_leaf])
    var sh_dag: ExtNode = ExtBlocks[ExtNode](
        [sh_pair, ExtOpt[ExtNode](Optional(sh_leaf))],
        [ExtZero(), ExtNeg[ExtNode](sh_leaf)],
    )
    var unfolded = to_owned(sh_dag)
    assert_equal(structural_hash(sh_dag), structural_hash(unfolded))
    var refrozen = freeze(unfolded^)
    assert_true(structural_eq(sh_dag, refrozen))
    assert_equal(structural_hash(sh_dag), structural_hash(refrozen))

    # 8. Consuming fp.rewrite on multi-List + Optional + Array & mid-rewrite typed ExtErr raise
    var blk_owned: ExtOwned = ExtBlocks[ExtOwned](
        [ExtOwned(ExtLit(1)), ExtOwned(ExtLit(2))],
        [ExtOwned(ExtLit(3)), ExtOwned(ExtLit(4))],
    )
    var blk_rw = fp.rewrite(
        blk_owned^,
        lambda (var l: ExtLit) -> ExtOwned: ExtOwned(ExtLit(l.value * 10)),
    )
    assert_equal(bottom_up_fold(blk_rw, ExtSumFold()), 100)

    var rerr_drops = 0
    var redptr = Pointer(to=rerr_drops).unsafe_origin_cast[MutUntrackedOrigin]()
    var rerr_pair: Array[ExtResOwned, 2] = [
        ExtResOwned(ExtResLeaf(-1, ExtDropToken(1, redptr))),
        ExtResOwned(ExtResLeaf(2, ExtDropToken(2, redptr))),
    ]
    var rerr_tree: ExtResOwned = ExtResList[ExtResOwned](
        [
            ExtResOwned(
                ExtResAdd[ExtResOwned](
                    ExtResLeaf(-5, ExtDropToken(3, redptr)),
                    ExtResLeaf(9, ExtDropToken(4, redptr)),
                    ExtDropToken(5, redptr),
                )
            )
        ],
        Optional(ExtResOwned(ExtResLeaf(7, ExtDropToken(6, redptr)))),
        rerr_pair^,
        ExtDropToken(7, redptr),
    )
    var rw_err_code = 0
    try:
        _ = fp.rewrite(rerr_tree^, _raise_on_neg)
    except e:
        rw_err_code = e.code
    assert_equal(rw_err_code, 55)
    assert_equal(rerr_drops, 7)  # zero leaks on mid-rewrite unwind!

    # 9. fp.match on OwnedNode[F] and CustomLayered with fp.when guards (accept + decline) + typed raise
    var g_even: ExtOwned = ExtAdd[ExtOwned](ExtLit(4), ExtLit(3))
    var g_val = -1
    try:
        g_val = fp.match(
            g_even,
            fp.when[_guard_is_even, _match_even],
            _match_odd,
            lambda (z: ExtZero) -> Int: 0,
            lambda (a: ExtAdd[Int]) -> Int: a.left + a.right,
            lambda (n: ExtNeg[Int]) -> Int: -n.inner,
            lambda (p: ExtPairArr[Int]) -> Int: p.kids[0] + p.kids[1],
            lambda (b: ExtBlocks[Int]) -> Int: 0,
            lambda (o: ExtOpt[Int]) -> Int: 0,
        )
    except _:
        assert_false(True)
    assert_equal(g_val, 44)  # 4*10 + (3+1)

    var g_boom = CustomLayered(ExtAdd[Indirect[CustomLayered]](Indirect(CustomLayered(ExtLit(88))), Indirect(CustomLayered(ExtLit(1)))))
    var g_err = 0
    try:
        _ = fp.match(
            g_boom,
            fp.when[_guard_is_even, _match_even],
            _match_odd,
            lambda (z: ExtZero) -> Int: 0,
            lambda (a: ExtAdd[Int]) -> Int: a.left + a.right,
            lambda (n: ExtNeg[Int]) -> Int: -n.inner,
            lambda (p: ExtPairArr[Int]) -> Int: p.kids[0] + p.kids[1],
            lambda (b: ExtBlocks[Int]) -> Int: 0,
            lambda (o: ExtOpt[Int]) -> Int: 0,
        )
    except e:
        g_err = e.code
    assert_equal(g_err, 88)

    # 10. mut_rewrite over List[OwnedNode[F]] + mid-rewrite error unwind
    var mrw_ok: ExtOwned = ExtBlocks[ExtOwned](
        [ExtOwned(ExtLit(1)), ExtOwned(ExtLit(2))],
        [ExtOwned(ExtLit(3))],
    )
    var h_ok = FailingListMutRw(fail_on=999)
    try:
        mut_rewrite(mrw_ok, h_ok)
    except _:
        assert_false(True)
    assert_true(mrw_ok.isa[ExtLit]())
    assert_equal(mrw_ok[ExtLit].value, 306)

    var mrw_fail: ExtOwned = ExtBlocks[ExtOwned](
        [ExtOwned(ExtLit(1)), ExtOwned(ExtLit(77))],
        [ExtOwned(ExtLit(3))],
    )
    var h_fail = FailingListMutRw(fail_on=77)
    var mrw_err = 0
    try:
        mut_rewrite(mrw_fail, h_fail)
    except e:
        mrw_err = e.code
    assert_equal(mrw_err, 77)

    # 11. Cross-symmetric 30-level DAG structural_eq(Add(X, Y), Add(Y, X))
    var sx: ExtNode = ExtLit(5)
    var sy: ExtNode = ExtLit(5)
    for _ in range(30):
        var nx: ExtNode = ExtAdd[ExtNode](sx, sy)
        var ny: ExtNode = ExtAdd[ExtNode](sy, sx)
        sx = nx
        sy = ny
    assert_true(structural_eq(sx, sy))
    assert_equal(structural_hash(sx), structural_hash(sy))

    # 12. Zero-sized Owned[ExtZero] construction, deref, deref_mut, take, drop
    var zbox = Owned(ExtZero())
    _ = zbox.deref()
    _ = zbox.deref_mut()
    var ztaken = zbox^.take()
    assert_true(ztaken == ExtZero())
    var zbox2 = Owned(ExtZero())
    _ = zbox2^


# ----------------------------------------------------------------- Pass 3 fixtures & regression tests

@fieldwise_init
struct P3RLeaf(Movable):
    var tok: ExtDropToken


@fieldwise_init
struct P3RWrap(Movable):
    var next: Owned[P3OuterBox]
    var tok: ExtDropToken


union P3RUnion(Reclaimable):
    case leaf(P3RLeaf)
    case wrap(P3RWrap)

    def reclaim_children(mut self, mut queue: ReclaimQueue):
        match self:
            case .leaf(_):
                pass
            case .wrap(ref v):
                queue.reclaim(v)


@fieldwise_init
struct P3OuterBox(Movable):
    var opt_u: Optional[P3RUnion]
    var list_u: List[P3RUnion]


@fieldwise_init
struct P3InLeaf(Movable):
    var tok: ExtDropToken


@fieldwise_init
struct P3InWrap(Movable):
    var next: Owned[P3OuterInlineList]
    var tok: ExtDropToken


struct P3InSum(InductiveUnion, Movable):
    comptime Cases = Cases[P3InLeaf, P3InWrap]
    comptime Child = Owned[P3OuterInlineList]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


@fieldwise_init
struct P3OuterInlineList(Movable):
    var items: List[P3InSum]


@fieldwise_init
struct P3InnerMut(Movable):
    var back: Optional[Owned[P3OuterWrap]]
    var tok: ExtDropToken


@fieldwise_init
struct P3PlainWrap(Movable):
    var inner: Owned[P3InnerMut]


@fieldwise_init
struct P3OuterWrap(Movable):
    var wrapped: P3PlainWrap
    var tok: ExtDropToken


@fieldwise_init
struct P3SibLeaf(Movable):
    var tok: ExtDropToken


struct P3SibSum(InductiveUnion, Movable):
    comptime Cases = Cases[P3SibLeaf]
    comptime Child = Owned[P3SibSum]
    var _value: Self.Cases.Subject
    var sibling_next: Optional[Owned[P3SibSum]]

    def __init__(out self, var leaf: P3SibLeaf, var sib: Optional[Owned[P3SibSum]]):
        self._value = Self.Cases.Subject(leaf^)
        self.sibling_next = sib^

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


@fieldwise_init
struct P3AlignLeaf(Copyable, Equatable):
    var vec: SIMD[DType.float64, 8]


@fieldwise_init
struct P3AlignWrap[R: Value](Movable):
    var inner: Self.R
    var bias: SIMD[DType.float64, 8]


struct P3AlignData(Data):
    comptime Layer[R: Value] = Cases[P3AlignLeaf, P3AlignWrap[R]]


struct P3FailGraphVis(GraphVisitor):
    comptime Node = Int
    comptime Error = ExtErr
    var fail_node: Int
    var visited: List[Int]

    def __init__(out self, fail_node: Int):
        self.fail_node = fail_node
        self.visited = List[Int]()

    def visit(mut self, node: Int) raises ExtErr -> Bool:
        if node == self.fail_node:
            raise ExtErr(node)
        self.visited.append(node)
        return True


struct P3FailBorrowVis(BorrowVisitor):
    comptime Error = ExtErr
    var fail_val: Int
    var visited: List[Int]

    def __init__(out self, fail_val: Int):
        self.fail_val = fail_val
        self.visited = List[Int]()

    def visit[C: Value](mut self, ref payload: C) raises ExtErr:
        comptime if C == ExtLit:
            var v = rebind[ExtLit](payload).value
            if v == self.fail_val:
                raise ExtErr(v)
            self.visited.append(v)


def _p3_guard_raise_b16(w: B16[Big17Owned]) raises ExtErr -> Bool:
    if w.inner.isa[B0]() and w.inner[B0].v < 0:
        raise ExtErr(11)
    return w.inner.isa[B0]() and w.inner[B0].v == 99


def _p3_guard_false_b16(w: B16[Big17Owned]) -> Bool:
    return False


def _p3_zero_b16(var w: B16[Big17Owned]) -> Big17Owned:
    return Big17Owned(B0(0))


def _p3_guard_pair_gt100(p: ExtPairArr[Int]) -> Bool:
    return p.kids[0] + p.kids[1] > 100


def _p3_use_pair(p: ExtPairArr[Int]) -> Int:
    return p.kids[0] + p.kids[1]


def _p3_fallback_raw_pair(p: ExtPairArr[ExtNode]) -> Int:
    return 777


def test_pass3_reclaim_visit_and_alignment() raises:
    # 1. Iterative teardown of Optional[ReclaimableUnion] and List[ReclaimableUnion] (50,000 deep!)
    var d1 = 0
    var dp1 = Pointer(to=d1).unsafe_origin_cast[MutUntrackedOrigin]()
    comptime depth = 50_000
    var cur_opt = Owned(P3OuterBox(Optional(P3RUnion.leaf(P3RLeaf(ExtDropToken(0, dp1)))), List[P3RUnion]()))
    for i in range(1, depth + 1):
        if i % 2 == 0:
            cur_opt = Owned(
                P3OuterBox(Optional(P3RUnion.wrap(P3RWrap(cur_opt^, ExtDropToken(i, dp1)))), List[P3RUnion]())
            )
        else:
            var lst = List[P3RUnion]()
            lst.append(P3RUnion.wrap(P3RWrap(cur_opt^, ExtDropToken(i, dp1))))
            cur_opt = Owned(P3OuterBox(None, lst^))
    assert_equal(d1, 0)
    _ = cur_opt^
    assert_equal(d1, depth + 1)

    # 2. Iterative teardown of List[InlineSumView] (50,000 deep!)
    var d2 = 0
    var dp2 = Pointer(to=d2).unsafe_origin_cast[MutUntrackedOrigin]()
    var cur_in = Owned(P3OuterInlineList([P3InSum(P3InLeaf(ExtDropToken(0, dp2)))]))
    for i in range(1, depth + 1):
        cur_in = Owned(P3OuterInlineList([P3InSum(P3InWrap(cur_in^, ExtDropToken(i, dp2)))]))
    assert_equal(d2, 0)
    _ = cur_in^
    assert_equal(d2, depth + 1)

    # 3. Iterative teardown of mutually-recursive plain wrapper struct (25,000 pairs = 50,001 tokens!)
    var d3 = 0
    var dp3 = Pointer(to=d3).unsafe_origin_cast[MutUntrackedOrigin]()
    comptime pairs = 25_000
    var cur_w = Owned(P3OuterWrap(P3PlainWrap(Owned(P3InnerMut(None, ExtDropToken(0, dp3)))), ExtDropToken(1, dp3)))
    for i in range(1, pairs + 1):
        var inner = Owned(P3InnerMut(Optional(cur_w^), ExtDropToken(i * 2, dp3)))
        cur_w = Owned(P3OuterWrap(P3PlainWrap(inner^), ExtDropToken(i * 2 + 1, dp3)))
    assert_equal(d3, 0)
    _ = cur_w^
    assert_equal(d3, (pairs + 1) * 2)

    # 4. Iterative teardown of inline SumView with sibling handle field outside Cases.Subject (50,000 deep!)
    var d4 = 0
    var dp4 = Pointer(to=d4).unsafe_origin_cast[MutUntrackedOrigin]()
    var cur_sib = Owned(P3SibSum(P3SibLeaf(ExtDropToken(0, dp4)), None))
    for i in range(1, depth + 1):
        cur_sib = Owned(P3SibSum(P3SibLeaf(ExtDropToken(i, dp4)), Optional(cur_sib^)))
    assert_equal(d4, 0)
    _ = cur_sib^
    assert_equal(d4, depth + 1)

    # 5. dag_visit_memoized does NOT poison GraphScratch when visitor.visit raises
    var ug = UnwindGraph()
    var gscratch = GraphScratch[UInt8](64)
    var gv1 = P3FailGraphVis(fail_node=1)
    var g_caught = 0
    try:
        dag_visit_memoized(ug, 2, gv1, gscratch)
    except e:
        g_caught = e.code
    assert_equal(g_caught, 1)
    assert_equal(len(gv1.visited), 1)
    assert_equal(gv1.visited[0], 2)
    var gv2 = P3FailGraphVis(fail_node=-1)
    try:
        dag_visit_memoized(ug, 1, gv2, gscratch, keep_memo=True)
    except _:
        assert_false(True)
    assert_equal(len(gv2.visited), 2)
    assert_equal(gv2.visited[0], 1)
    assert_equal(gv2.visited[1], 0)

    # 6. borrowed_visit_memoized does NOT poison GraphScratch when visitor.visit raises
    var bad_leaf: ExtNode = ExtLit(99)
    var bad_root: ExtNode = ExtPairArr[ExtNode]([bad_leaf, bad_leaf])
    var bscratch = GraphScratch[UInt8](64)
    var bv1 = P3FailBorrowVis(fail_val=99)
    var b_caught = 0
    try:
        borrowed_visit_memoized(bad_root, bv1, bscratch)
    except e:
        b_caught = e.code
    assert_equal(b_caught, 99)
    var bv2 = P3FailBorrowVis(fail_val=-1)
    try:
        borrowed_visit_memoized(bad_leaf, bv2, bscratch, keep_memo=True)
    except _:
        assert_false(True)
    assert_equal(len(bv2.visited), 1)
    assert_equal(bv2.visited[0], 99)

    # 7. 64-byte aligned SIMD payloads across Node, OwnedNode, Indirect, Owned, freeze, to_owned
    var v1 = SIMD[DType.float64, 8](1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0)
    var v2 = SIMD[DType.float64, 8](10.0)
    var a_owned: OwnedNode[P3AlignData] = P3AlignWrap[OwnedNode[P3AlignData]](P3AlignLeaf(v1), v2)
    var a_node = freeze(a_owned^)
    var a_owned2 = to_owned(a_node)
    var a_node2 = freeze(a_owned2^)
    assert_true(structural_eq(a_node, a_node2))
    var a_ind = Indirect(P3AlignLeaf(v1))
    var a_box = Owned(P3AlignLeaf(v1))
    assert_true(a_ind.deref().vec == a_box.deref().vec)

    # 8. 17-ctor OwnedNode: double-declining when_owned, raising guard, catch-all match, 2-tuple match
    var o17: Big17Owned = B16[Big17Owned](B0(5))
    var m17 = -1
    var is_b16 = False
    try:
        var o17_rw = fp.rewrite(
            o17^,
            when_owned[_p3_guard_false_b16, _p3_zero_b16],
            when_owned[_p3_guard_raise_b16, _p3_zero_b16],
        )
        is_b16 = o17_rw.isa[B16[Big17Owned]]()
        m17 = fp.match(
            o17_rw,
            lambda (w: B16[Int]) -> Int: w.inner + 1,
            lambda (l: B0) -> Int: l.v,
            lambda (whole: Big17Owned) -> Int: 0,
        )
    except _:
        pass
    assert_true(is_b16)
    assert_equal(m17, 6)

    var o17_boom: Big17Owned = B16[Big17Owned](B0(-1))
    var g_err = 0
    try:
        _ = fp.rewrite(o17_boom^, when_owned[_p3_guard_raise_b16, _p3_zero_b16])
    except e:
        g_err = e.code
    assert_equal(g_err, 11)

    var t1: Big17Owned = B0(3)
    var t2: Big17Owned = B15(4)
    var tup = fp.match(
        (t1^, t2^),
        lambda (a: B0, b: B15) -> Int: a.v + b.v,
        lambda (a: Big17Owned, b: Big17Owned) -> Int: -1,
    )
    assert_equal(tup, 7)

    # 9. Guard decline on folded Array[Int, 2] -> fallback to raw Array[ExtNode, 2]
    var ap: ExtNode = ExtPairArr[ExtNode]([ExtNode(ExtLit(10)), ExtNode(ExtLit(20))])
    var am = fp.match(
        ap,
        lambda (l: ExtLit) -> Int: l.value,
        lambda (z: ExtZero) -> Int: 0,
        lambda (a: ExtAdd[Int]) -> Int: a.left + a.right,
        lambda (n: ExtNeg[Int]) -> Int: -n.inner,
        fp.when[_p3_guard_pair_gt100, _p3_use_pair],
        _p3_fallback_raw_pair,
        lambda (b: ExtBlocks[Int]) -> Int: 0,
        lambda (o: ExtOpt[Int]) -> Int: 0,
    )
    assert_equal(am, 777)

    # 10. Deep (> 64) _run_general with Next + List spilling _SmallStack
    var deep_next: ExtNode = ExtLit(42)
    for _ in range(150):
        deep_next = ExtBlocks[ExtNode]([deep_next], List[ExtNode]())
    var deep_res = fp.match(
        deep_next,
        lambda (l: ExtLit) -> Int: l.value,
        lambda (z: ExtZero) -> Int: 0,
        lambda (a: ExtAdd[Int]) -> Int: 0,
        lambda (n: ExtNeg[Int]) -> Int: 0,
        lambda (p: ExtPairArr[Int]) -> Int: 0,
        lambda (b: ExtBlocks[ExtNode]) -> Next[ExtNode]: Next(b.first[0]),
        lambda (o: ExtOpt[Int]) -> Int: 0,
    )
    assert_equal(deep_res, 42)


# ----------------------------------------------------------------- Pass 4 fixtures & regression tests

@fieldwise_init
struct P4RecNode(Movable):
    var children: Owned[List[Owned[P4RecNode]]]
    var tok: ExtDropToken


@fieldwise_init
struct P4ALeaf(Movable):
    var tok: ExtDropToken


@fieldwise_init
struct P4AWrap(Movable):
    var other: Node[P4MutB]
    var tok: ExtDropToken


struct P4MutA(Data):
    comptime Layer[R: Value] = Cases[P4ALeaf, P4AWrap]


@fieldwise_init
struct P4BWrap(Movable):
    var back: Node[P4MutA]
    var tok: ExtDropToken


struct P4MutB(Data):
    comptime Layer[R: Value] = Cases[P4BWrap]


struct P4MoveRes(Movable, Deinitable):
    var val: Int
    var mcp: Pointer[Int, MutUntrackedOrigin]
    var mdp: Pointer[Int, MutUntrackedOrigin]
    var tok: ExtDropToken

    def __init__(
        out self,
        val: Int,
        mcp: Pointer[Int, MutUntrackedOrigin],
        mdp: Pointer[Int, MutUntrackedOrigin],
    ):
        mcp[] += 1
        self.val = val
        self.mcp = mcp
        self.mdp = mdp
        self.tok = ExtDropToken(mcp[], mdp)


@fieldwise_init
struct P4MLit(Copyable):
    var value: Int
    var mcp: Pointer[Int, MutUntrackedOrigin]
    var mdp: Pointer[Int, MutUntrackedOrigin]


@fieldwise_init
struct P4MAdd[R: Value](Movable):
    var left: Self.R
    var right: Self.R


@fieldwise_init
struct P4MList[R: Value](Movable):
    var items: List[Self.R]


struct P4MoveData(Data):
    comptime Layer[R: Value] = Cases[P4MLit, P4MAdd[R], P4MList[R]]


struct P4MoveLayered(LayeredInductive, Movable):
    comptime Of = P4MoveData
    comptime Cases = P4MoveData.Layer[Indirect[P4MoveLayered]]
    comptime Child = Indirect[P4MoveLayered]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


struct P4MoveFold(FoldHandler):
    comptime Result = P4MoveRes
    var mcp: Pointer[Int, MutUntrackedOrigin]
    var mdp: Pointer[Int, MutUntrackedOrigin]

    def __init__(out self, mcp: Pointer[Int, MutUntrackedOrigin], mdp: Pointer[Int, MutUntrackedOrigin]):
        self.mcp = mcp
        self.mdp = mdp

    def fold[C: Value](mut self, ref payload: C, children: Span[P4MoveRes, _]) -> P4MoveRes:
        comptime if C == ExtLit:
            return P4MoveRes(rebind[ExtLit](payload).value, self.mcp, self.mdp)
        var total = 0
        for i in range(len(children)):
            total += children[i].val
        return P4MoveRes(total, self.mcp, self.mdp)


struct P4MoveStatefulFold(StatefulFoldHandler):
    comptime Result = P4MoveRes
    comptime State = Int
    var mcp: Pointer[Int, MutUntrackedOrigin]
    var mdp: Pointer[Int, MutUntrackedOrigin]

    def __init__(out self, mcp: Pointer[Int, MutUntrackedOrigin], mdp: Pointer[Int, MutUntrackedOrigin]):
        self.mcp = mcp
        self.mdp = mdp

    def state_key(self, state: Int) -> UInt64:
        return UInt64(state)

    def child_state[C: Value](self, ref payload: C, state: Int, index: Int) -> Int:
        return state + 1

    def fold[C: Value](mut self, ref payload: C, state: Int, children: Span[P4MoveRes, _]) -> P4MoveRes:
        comptime if C == ExtLit:
            return P4MoveRes(rebind[ExtLit](payload).value + state * 10, self.mcp, self.mdp)
        var total = 0
        for i in range(len(children)):
            total += children[i].val
        return P4MoveRes(total, self.mcp, self.mdp)


struct P4MoveGraphFold(GraphFoldHandler):
    comptime Node = Int
    comptime Result = P4MoveRes
    var mcp: Pointer[Int, MutUntrackedOrigin]
    var mdp: Pointer[Int, MutUntrackedOrigin]

    def __init__(out self, mcp: Pointer[Int, MutUntrackedOrigin], mdp: Pointer[Int, MutUntrackedOrigin]):
        self.mcp = mcp
        self.mdp = mdp

    def fold(mut self, node: Int, state: NoneType, children: Span[P4MoveRes, _]) -> P4MoveRes:
        var v = 1 + (children[0].val if len(children) > 0 else 0)
        return P4MoveRes(v, self.mcp, self.mdp)


@fieldwise_init
struct P4Solo[R: Value](Movable):
    var val: Int
    var next: Optional[Self.R]


struct P4SoloData(Data):
    comptime Layer[R: Value] = Cases[P4Solo[R]]


struct P4PruneMutVis(MutVisitor):
    var visited_lits: Int
    var stop_after_first_lit: Bool

    def __init__(out self, stop_after_first_lit: Bool):
        self.visited_lits = 0
        self.stop_after_first_lit = stop_after_first_lit

    def visit[C: Value](mut self, mut payload: C):
        comptime if C == ExtLit:
            self.visited_lits += 1
            rebind[ExtLit](payload).value += 100

    def should_descend[C: Value](mut self, ref payload: C) -> Bool:
        comptime if C == ExtNeg[ExtOwned]:
            return False
        return True

    def should_stop(self) -> Bool:
        return self.stop_after_first_lit and self.visited_lits >= 1


struct P4PruneMutRw(MutRewriteHandler):
    comptime Target = ExtOwned
    var seen_lits: Int

    def __init__(out self):
        self.seen_lits = 0

    def should_descend[C: Value](mut self, ref payload: C) -> Bool:
        comptime if C == ExtNeg[ExtOwned]:
            return False
        return True

    def rewrite[C: Value](mut self, mut payload: C) -> Optional[ExtOwned]:
        comptime if C == ExtLit:
            self.seen_lits += 1
            rebind[ExtLit](payload).value += 50
        elif C == ExtNeg[ExtOwned]:
            return Optional(ExtOwned(ExtLit(-999)))
        return None


enum P4Color:
    case red
    case green
    case blue


union P4NativePayload(Copyable):
    case num(Int)
    case flag(Bool)


@fieldwise_init
struct P4NatLeaf(Copyable):
    var color: P4Color
    var payload: P4NativePayload


@fieldwise_init
struct P4NatWrap[R: Value](Movable):
    var inner: Self.R
    var color: P4Color
    var payload: P4NativePayload


struct P4NatData(Data):
    comptime Layer[R: Value] = Cases[P4NatLeaf, P4NatWrap[R]]


def _p4_payload_score(c: P4Color, p: P4NativePayload) -> Int:
    var base: Int
    match c:
        case .red:
            base = 1
        case .green:
            base = 2
        case .blue:
            base = 3
    match p:
        case .num(v):
            return base + v
        case .flag(b):
            return base + (10 if b else 0)


def test_pass4_direct_container_move_and_edges() raises:
    # 1. 50,000-deep Owned[List[Owned[P4RecNode]]] direct container teardown
    var d1 = 0
    var dp1 = Pointer(to=d1).unsafe_origin_cast[MutUntrackedOrigin]()
    comptime depth = 50_000
    var cur = Owned(P4RecNode(Owned(List[Owned[P4RecNode]]()), ExtDropToken(0, dp1)))
    for i in range(1, depth + 1):
        var lst = List[Owned[P4RecNode]]()
        lst.append(cur^)
        cur = Owned(P4RecNode(Owned(lst^), ExtDropToken(i, dp1)))
    assert_equal(d1, 0)
    _ = cur^
    assert_equal(d1, depth + 1)

    # 2. 50,001-node mutually-recursive Node[P4MutA] <-> Node[P4MutB] teardown
    var d2 = 0
    var dp2 = Pointer(to=d2).unsafe_origin_cast[MutUntrackedOrigin]()
    comptime pairs = 25_000
    var cur_a = Node[P4MutA](P4ALeaf(ExtDropToken(0, dp2)))
    for i in range(1, pairs + 1):
        var cur_b = Node[P4MutB](P4BWrap(cur_a^, ExtDropToken(i * 2 - 1, dp2)))
        cur_a = Node[P4MutA](P4AWrap(cur_b^, ExtDropToken(i * 2, dp2)))
    assert_equal(d2, 0)
    _ = cur_a^
    assert_equal(d2, pairs * 2 + 1)

    # 3. Move-only Result (P4MoveRes) across all 6 fold/match engines with exact drop counts
    var md = 0
    var mdp = Pointer(to=md).unsafe_origin_cast[MutUntrackedOrigin]()
    var mc = 0
    var mcp = Pointer(to=mc).unsafe_origin_cast[MutUntrackedOrigin]()

    # 3a. bottom_up_fold: fixed arity (ExtAdd) and general arity (ExtBlocks with 5 children)
    var m_fixed: ExtNode = ExtAdd[ExtNode](ExtLit(10), ExtLit(32))
    var mf1 = P4MoveFold(mcp, mdp)
    var mr1 = bottom_up_fold_mut(m_fixed, mf1)
    assert_equal(mr1.val, 42)
    _ = mr1^
    assert_equal(md, mc)

    var m_gen: ExtNode = ExtBlocks[ExtNode](
        [ExtNode(ExtLit(1)), ExtNode(ExtLit(2)), ExtNode(ExtLit(3))],
        [ExtNode(ExtLit(4)), ExtNode(ExtLit(5))],
    )
    var mf2 = P4MoveFold(mcp, mdp)
    var mr2 = bottom_up_fold_mut(m_gen, mf2)
    assert_equal(mr2.val, 15)
    _ = mr2^
    assert_equal(md, mc)

    # 3b. stateful_fold
    var msf = P4MoveStatefulFold(mcp, mdp)
    var mr3 = stateful_fold_mut(m_fixed, msf, 0)
    assert_equal(mr3.val, 62)  # (10 + 10) + (32 + 10)
    _ = mr3^
    assert_equal(md, mc)

    # 3c. dag_fold
    var mg = UnwindGraph()
    var mgf = P4MoveGraphFold(mcp, mdp)
    var mr4 = dag_fold(mg, 4, mgf)
    assert_equal(mr4.val, 5)
    _ = mr4^
    assert_equal(md, mc)

    # 3d. fp.match on Node[P4MoveData] (_run_fast and _run_general with Next)
    comptime P4MNode = Node[P4MoveData]
    comptime P4MOwned = OwnedNode[P4MoveData]
    var mn_list: P4MNode = P4MList[P4MNode]([
        P4MNode(P4MLit(1, mcp, mdp)),
        P4MNode(P4MLit(2, mcp, mdp)),
        P4MNode(P4MLit(3, mcp, mdp)),
        P4MNode(P4MLit(4, mcp, mdp)),
        P4MNode(P4MLit(5, mcp, mdp)),
    ])
    var mr5 = fp.match(
        mn_list,
        lambda (l: P4MLit) -> P4MoveRes: P4MoveRes(l.value, l.mcp, l.mdp),
        lambda (a: P4MAdd[P4MoveRes]) -> P4MoveRes: P4MoveRes(a.left.val + a.right.val, a.left.mcp, a.left.mdp),
        lambda (xs: P4MList[P4MoveRes]) -> P4MoveRes: P4MoveRes(
            xs.items[0].val + xs.items[1].val + xs.items[2].val + xs.items[3].val + xs.items[4].val,
            xs.items[0].mcp,
            xs.items[0].mdp,
        ),
    )
    assert_equal(mr5.val, 15)
    _ = mr5^
    assert_equal(md, mc)

    var mn_next: P4MNode = P4MList[P4MNode]([
        P4MNode(P4MAdd[P4MNode](P4MLit(10, mcp, mdp), P4MLit(32, mcp, mdp)))
    ])
    var mr6 = fp.match(
        mn_next,
        lambda (l: P4MLit) -> P4MoveRes: P4MoveRes(l.value, l.mcp, l.mdp),
        lambda (a: P4MAdd[P4MoveRes]) -> P4MoveRes: P4MoveRes(a.left.val + a.right.val, a.left.mcp, a.left.mdp),
        lambda (xs: P4MList[P4MNode]) -> Next[P4MNode]: Next(xs.items[0]),
    )
    assert_equal(mr6.val, 42)
    _ = mr6^
    assert_equal(md, mc)

    # 3e. fp.match on OwnedNode[P4MoveData]
    var mo_tree: P4MOwned = P4MAdd[P4MOwned](P4MLit(11, mcp, mdp), P4MLit(22, mcp, mdp))
    var mr7 = fp.match(
        mo_tree,
        lambda (l: P4MLit) -> P4MoveRes: P4MoveRes(l.value, l.mcp, l.mdp),
        lambda (a: P4MAdd[P4MoveRes]) -> P4MoveRes: P4MoveRes(a.left.val + a.right.val, a.left.mcp, a.left.mdp),
        lambda (xs: P4MList[P4MoveRes]) -> P4MoveRes: P4MoveRes(xs.items[0].val, xs.items[0].mcp, xs.items[0].mdp),
    )
    assert_equal(mr7.val, 33)
    _ = mr7^
    assert_equal(md, mc)

    # 3f. fp.match on CustomLayered (P4MoveLayered)
    var mc_tree = P4MoveLayered(
        P4MAdd[Indirect[P4MoveLayered]](
            Indirect(P4MoveLayered(P4MLit(13, mcp, mdp))),
            Indirect(P4MoveLayered(P4MLit(29, mcp, mdp))),
        )
    )
    var mr8 = fp.match(
        mc_tree,
        lambda (l: P4MLit) -> P4MoveRes: P4MoveRes(l.value, l.mcp, l.mdp),
        lambda (a: P4MAdd[P4MoveRes]) -> P4MoveRes: P4MoveRes(a.left.val + a.right.val, a.left.mcp, a.left.mdp),
        lambda (xs: P4MList[P4MoveRes]) -> P4MoveRes: P4MoveRes(xs.items[0].val, xs.items[0].mcp, xs.items[0].mdp),
    )
    assert_equal(mr8.val, 42)
    _ = mr8^
    assert_equal(md, mc)
    assert_true(mc >= 24)

    # 4. Zero-sized return R (ExtZero and NoneType) in fp.match on Node, OwnedNode, CustomLayered
    var m_owned: ExtOwned = ExtAdd[ExtOwned](ExtLit(11), ExtLit(22))
    var m_cust = CustomLayered(
        ExtAdd[Indirect[CustomLayered]](
            Indirect(CustomLayered(ExtLit(13))),
            Indirect(CustomLayered(ExtLit(29))),
        )
    )
    var zn = fp.match(
        m_fixed,
        lambda (l: ExtLit) -> ExtZero: ExtZero(),
        lambda (z: ExtZero) -> ExtZero: ExtZero(),
        lambda (a: ExtAdd[ExtZero]) -> ExtZero: ExtZero(),
        lambda (n: ExtNeg[ExtZero]) -> ExtZero: ExtZero(),
        lambda (p: ExtPairArr[ExtZero]) -> ExtZero: ExtZero(),
        lambda (b: ExtBlocks[ExtZero]) -> ExtZero: ExtZero(),
        lambda (o: ExtOpt[ExtZero]) -> ExtZero: ExtZero(),
    )
    assert_true(zn == ExtZero())
    var zo = fp.match(
        m_owned,
        lambda (l: ExtLit) -> ExtZero: ExtZero(),
        lambda (z: ExtZero) -> ExtZero: ExtZero(),
        lambda (a: ExtAdd[ExtZero]) -> ExtZero: ExtZero(),
        lambda (n: ExtNeg[ExtZero]) -> ExtZero: ExtZero(),
        lambda (p: ExtPairArr[ExtZero]) -> ExtZero: ExtZero(),
        lambda (b: ExtBlocks[ExtZero]) -> ExtZero: ExtZero(),
        lambda (o: ExtOpt[ExtZero]) -> ExtZero: ExtZero(),
    )
    assert_true(zo == ExtZero())
    var zc = fp.match(
        m_cust,
        lambda (l: ExtLit) -> ExtZero: ExtZero(),
        lambda (z: ExtZero) -> ExtZero: ExtZero(),
        lambda (a: ExtAdd[ExtZero]) -> ExtZero: ExtZero(),
        lambda (n: ExtNeg[ExtZero]) -> ExtZero: ExtZero(),
        lambda (p: ExtPairArr[ExtZero]) -> ExtZero: ExtZero(),
        lambda (b: ExtBlocks[ExtZero]) -> ExtZero: ExtZero(),
        lambda (o: ExtOpt[ExtZero]) -> ExtZero: ExtZero(),
    )
    assert_true(zc == ExtZero())

    _ = fp.match(
        m_fixed,
        lambda (l: ExtLit) -> NoneType: None,
        lambda (z: ExtZero) -> NoneType: None,
        lambda (a: ExtAdd[NoneType]) -> NoneType: None,
        lambda (n: ExtNeg[NoneType]) -> NoneType: None,
        lambda (p: ExtPairArr[NoneType]) -> NoneType: None,
        lambda (b: ExtBlocks[NoneType]) -> NoneType: None,
        lambda (o: ExtOpt[NoneType]) -> NoneType: None,
    )
    _ = fp.match(
        m_owned,
        lambda (l: ExtLit) -> NoneType: None,
        lambda (z: ExtZero) -> NoneType: None,
        lambda (a: ExtAdd[NoneType]) -> NoneType: None,
        lambda (n: ExtNeg[NoneType]) -> NoneType: None,
        lambda (p: ExtPairArr[NoneType]) -> NoneType: None,
        lambda (b: ExtBlocks[NoneType]) -> NoneType: None,
        lambda (o: ExtOpt[NoneType]) -> NoneType: None,
    )
    _ = fp.match(
        m_cust,
        lambda (l: ExtLit) -> NoneType: None,
        lambda (z: ExtZero) -> NoneType: None,
        lambda (a: ExtAdd[NoneType]) -> NoneType: None,
        lambda (n: ExtNeg[NoneType]) -> NoneType: None,
        lambda (p: ExtPairArr[NoneType]) -> NoneType: None,
        lambda (b: ExtBlocks[NoneType]) -> NoneType: None,
        lambda (o: ExtOpt[NoneType]) -> NoneType: None,
    )

    # 5. 1-constructor OwnedNode[P4SoloData] in fp.match
    var solo: OwnedNode[P4SoloData] = P4Solo[OwnedNode[P4SoloData]](
        10,
        Optional(
            OwnedNode[P4SoloData](
                P4Solo[OwnedNode[P4SoloData]](
                    20,
                    Optional(OwnedNode[P4SoloData](P4Solo[OwnedNode[P4SoloData]](12, None))),
                )
            )
        ),
    )
    var solo_sum = fp.match(
        solo,
        lambda (s: P4Solo[Int]) -> Int: s.val + s.next.or_else(0),
    )
    assert_equal(solo_sum, 42)

    # 6. mut_visit (should_descend=False, should_stop=True) and mut_rewrite (should_descend=False)
    var pv_tree: ExtOwned = ExtAdd[ExtOwned](
        ExtNeg[ExtOwned](ExtLit(5)),
        ExtLit(7),
    )
    var pv1 = P4PruneMutVis(stop_after_first_lit=False)
    mut_visit(pv_tree, pv1)
    assert_equal(pv1.visited_lits, 1)  # Neg branch pruned; only right Lit(7) visited
    assert_equal(pv_tree[ExtAdd[ExtOwned]].left[ExtNeg[ExtOwned]].inner[ExtLit].value, 5)
    assert_equal(pv_tree[ExtAdd[ExtOwned]].right[ExtLit].value, 107)

    var ps_tree: ExtOwned = ExtAdd[ExtOwned](ExtLit(1), ExtLit(2))
    var pv2 = P4PruneMutVis(stop_after_first_lit=True)
    mut_visit(ps_tree, pv2)
    assert_equal(pv2.visited_lits, 1)
    assert_equal(ps_tree[ExtAdd[ExtOwned]].left[ExtLit].value, 101)
    assert_equal(ps_tree[ExtAdd[ExtOwned]].right[ExtLit].value, 2)

    var prw_tree: ExtOwned = ExtAdd[ExtOwned](
        ExtNeg[ExtOwned](ExtLit(5)),
        ExtLit(7),
    )
    var prw = P4PruneMutRw()
    mut_rewrite(prw_tree, prw)
    assert_equal(prw.seen_lits, 1)  # Neg's child Lit(5) skipped; right Lit(7) rewritten to 57
    assert_equal(prw_tree[ExtAdd[ExtOwned]].left[ExtLit].value, -999)
    assert_equal(prw_tree[ExtAdd[ExtOwned]].right[ExtLit].value, 57)

    # 7. Non-recursive native enum and union payload fields inside Node[F], OwnedNode[F], and Owned[T]
    var n_owned: OwnedNode[P4NatData] = P4NatWrap[OwnedNode[P4NatData]](
        P4NatLeaf(P4Color.green, P4NativePayload.num(30)),
        P4Color.blue,
        P4NativePayload.flag(True),
    )
    var n_shared = freeze(n_owned^)
    var n_score = fp.match(
        n_shared,
        lambda (l: P4NatLeaf) -> Int: _p4_payload_score(l.color, l.payload),
        lambda (w: P4NatWrap[Int]) -> Int: w.inner + _p4_payload_score(w.color, w.payload),
    )
    assert_equal(n_score, 45)  # (2 + 30) + (3 + 10)
    var n_roundtrip = to_owned(n_shared)
    var n_score2 = fp.match(
        n_roundtrip,
        lambda (l: P4NatLeaf) -> Int: _p4_payload_score(l.color, l.payload),
        lambda (w: P4NatWrap[Int]) -> Int: w.inner + _p4_payload_score(w.color, w.payload),
    )
    assert_equal(n_score2, 45)
    var box_u = Owned(P4NativePayload.num(99))
    var box_c = Owned(P4Color.red)
    assert_equal(_p4_payload_score(box_c.deref(), box_u.deref()), 100)


# ----------------------------------------------------------------- Pass 5 fixtures & regression tests

@fieldwise_init
struct P5Lit(Copyable, Equatable):
    var v: Int
    var cp: Pointer[Int, MutUntrackedOrigin]


@fieldwise_init
struct P5Add[R: Value](Movable):
    var a: Self.R
    var b: Self.R
    var cp: Pointer[Int, MutUntrackedOrigin]


@fieldwise_init
struct P5If[R: Value](Movable):
    var cond: Self.R
    var then: Self.R
    var other: Self.R
    var cp: Pointer[Int, MutUntrackedOrigin]


struct P5NextData(Data):
    comptime Layer[R: Value] = Cases[P5Lit, P5Add[R], P5If[R]]


comptime P5NextNode = Node[P5NextData]


def _p5_eval_lit(l: P5Lit) -> Int:
    l.cp[] += 1
    return l.v


def _p5_eval_add(a: P5Add[Int]) -> Int:
    a.cp[] += 1
    return a.a + a.b


def _p5_eval_if(i: P5If[P5NextNode]) -> Next[P5NextNode]:
    i.cp[] += 1
    return Next(i.then)


def _p5_guard_take_then(i: P5If[P5NextNode]) -> Bool:
    return i.cond.isa[P5Lit]() and i.cond[P5Lit].v != 0


def _p5_eval_if_else(i: P5If[P5NextNode]) -> Next[P5NextNode]:
    i.cp[] += 1
    return Next(i.other)


# Direct-case inline SumView inside an outer node for 50,000-deep iterative teardown
struct P5DirectSum(SumView, Movable):
    comptime Cases = Cases[Int, Owned[P5DirectOuter]]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


@fieldwise_init
struct P5DirectOuter(Movable):
    var body: P5DirectSum
    var tok: ExtDropToken


# Idiomatic native Mojo union with primitive Int case + direct Owned/List[Owned] child cases
union P5NatDirect(MutInductiveUnion, Reclaimable):
    comptime Cases = Cases[Int, Owned[P5NatDirect], List[Owned[P5NatDirect]]]
    comptime Child = Owned[P5NatDirect]
    case num(Int)
    case neg(Owned[P5NatDirect])
    case seq(List[Owned[P5NatDirect]])

    def tag(self) -> Int:
        match self:
            case .num(_):
                return 0
            case .neg(_):
                return 1
            case .seq(_):
                return 2

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        comptime if i == 0:
            match self:
                case .num(ref v):
                    return Self.Cases.project_payload[i](self, v)
                case _:
                    abort()
        elif i == 1:
            match self:
                case .neg(ref v):
                    return Self.Cases.project_payload[i](self, v)
                case _:
                    abort()
        else:
            match self:
                case .seq(ref v):
                    return Self.Cases.project_payload[i](self, v)
                case _:
                    abort()

    def get_mut[o: MutOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        comptime if i == 0:
            match self:
                case .num(ref v):
                    return Self.Cases.project_payload_mut[o, i](v)
                case _:
                    abort()
        elif i == 1:
            match self:
                case .neg(ref v):
                    return Self.Cases.project_payload_mut[o, i](v)
                case _:
                    abort()
        else:
            match self:
                case .seq(ref v):
                    return Self.Cases.project_payload_mut[o, i](v)
                case _:
                    abort()

    def reclaim_children(mut self, mut queue: ReclaimQueue):
        match self:
            case .num(_):
                pass
            case .neg(ref v):
                queue.reclaim(v)
            case .seq(ref v):
                queue.reclaim(v)


struct P5NatDirectVis(BorrowVisitor):
    var nums: List[Int]

    def __init__(out self):
        self.nums = List[Int]()

    def visit[C: Value](mut self, ref payload: C):
        comptime if C == Int:
            self.nums.append(rebind[Int](payload))


struct P5NatDirectFold(FoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) -> Int:
        comptime if C == Int:
            return rebind[Int](payload)
        elif C == Owned[P5NatDirect]:
            return -children[0]
        else:
            var total = 0
            for i in range(len(children)):
                total += children[i]
            return total


struct P5NatDirectStateful(StatefulFoldHandler):
    comptime Result = Int
    comptime State = Int

    def __init__(out self):
        pass

    def state_key(self, state: Int) -> UInt64:
        return UInt64(state)

    def child_state[C: Value](self, ref payload: C, state: Int, index: Int) -> Int:
        comptime if C == Owned[P5NatDirect]:
            return state + 1
        return state

    def fold[C: Value](mut self, ref payload: C, state: Int, children: Span[Int, _]) -> Int:
        comptime if C == Int:
            return rebind[Int](payload) + state * 10
        var total = 0
        for i in range(len(children)):
            total += children[i]
        return total


struct P5NatDirectMutBump(MutVisitor):
    var delta: Int

    def __init__(out self, delta: Int):
        self.delta = delta

    def visit[C: Value](mut self, mut payload: C):
        comptime if C == Int:
            rebind[Int](payload) += self.delta


struct P5NatDirectMutRw(MutRewriteHandler):
    comptime Target = P5NatDirect

    def __init__(out self):
        pass

    def rewrite[C: Value](mut self, mut payload: C) -> Optional[P5NatDirect]:
        comptime if C == Owned[P5NatDirect]:
            ref ch = rebind[Owned[P5NatDirect]](payload)
            if ch.deref().tag() == 0:
                return Optional(P5NatDirect.num(-ch.deref().get[0]()))
        return None


# Direct-case ConsumableInductive + MutInductiveUnion backed by Cases.Subject
struct P5DirectConsume(MutInductiveUnion, ConsumableInductive, Movable):
    comptime Cases = Cases[Int, Owned[P5DirectConsume], List[Owned[P5DirectConsume]]]
    comptime Child = Owned[P5DirectConsume]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)

    def get_mut[o: MutOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project_mut[i](self)

    def take_case[i: Int](deinit self) -> Self.Cases.Case[i]:
        return Self.Cases.take[i](self._value^)


struct P5DirectConsumeFold(ConsumeFoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, var payload: C, var children: List[Int]) -> Int:
        comptime if C == Int:
            return rebind_var[Int](payload^)
        elif C == Owned[P5DirectConsume]:
            return -children[0]
        else:
            var total = 0
            for i in range(len(children)):
                total += children[i]
            return total


def test_pass5_next_memo_and_direct_cases() raises:
    # 1. 25-level shared DAG with Next in fp.match runs in O(N) (25 evals, NOT 2^25!)
    var lc = 0
    var ac = 0
    var ic = 0
    var lcp = Pointer(to=lc).unsafe_origin_cast[MutUntrackedOrigin]()
    var acp = Pointer(to=ac).unsafe_origin_cast[MutUntrackedOrigin]()
    var icp = Pointer(to=ic).unsafe_origin_cast[MutUntrackedOrigin]()
    var leaf: P5NextNode = P5Lit(1, lcp)
    var cond: P5NextNode = P5Lit(1, lcp)
    var cur: P5NextNode = leaf
    for _ in range(25):
        var add: P5NextNode = P5Add[P5NextNode](cur, cur, acp)
        cur = P5If[P5NextNode](cond, add, leaf, icp)
    var dag_res = fp.match(cur, _p5_eval_lit, _p5_eval_add, _p5_eval_if)
    assert_equal(dag_res, 33_554_432)
    assert_equal(lc, 1)
    assert_equal(ac, 25)
    assert_equal(ic, 25)

    # Guarded Next on the same 25-level DAG also runs in O(N)
    lc = 0
    ac = 0
    ic = 0
    var dag_res2 = fp.match(
        cur,
        _p5_eval_lit,
        _p5_eval_add,
        fp.when[_p5_guard_take_then, _p5_eval_if],
        _p5_eval_if_else,
    )
    assert_equal(dag_res2, 33_554_432)
    assert_equal(lc, 1)
    assert_equal(ac, 25)
    assert_equal(ic, 25)

    # 2. Next targeting an already-memoized shared node hits memo directly (zero redundant eval!)
    lc = 0
    ac = 0
    ic = 0
    var leaf7: P5NextNode = P5Lit(7, lcp)
    var sub: P5NextNode = P5Add[P5NextNode](leaf7, leaf7, acp)
    var root2: P5NextNode = P5Add[P5NextNode](sub, P5If[P5NextNode](cond, sub, leaf7, icp), acp)
    var r2 = fp.match(root2, _p5_eval_lit, _p5_eval_add, _p5_eval_if)
    assert_equal(r2, 28)
    assert_equal(lc, 1)
    assert_equal(ac, 2)  # sub + root2 only (NOT 3!)
    assert_equal(ic, 1)

    # 3. 50,000-deep DirectCaseSum (Cases[Int, Owned[Self]]) iterative teardown
    var drops = 0
    var dp = Pointer(to=drops).unsafe_origin_cast[MutUntrackedOrigin]()
    comptime depth = 50_000
    var chain = Owned(P5DirectOuter(P5DirectSum(0), ExtDropToken(0, dp)))
    for i in range(1, depth + 1):
        chain = Owned(P5DirectOuter(P5DirectSum(chain^), ExtDropToken(i, dp)))
    assert_equal(drops, 0)
    _ = chain^
    assert_equal(drops, depth + 1)

    # 4. Idiomatic native Mojo union with primitive Int + direct Owned + direct List[Owned] cases
    var kids1 = List[Owned[P5NatDirect]]()
    kids1.append(Owned(P5NatDirect.num(10)))
    kids1.append(Owned(P5NatDirect.neg(Owned(P5NatDirect.num(3)))))
    kids1.append(Owned(P5NatDirect.num(5)))
    var u1 = P5NatDirect.seq(kids1^)

    var kids2 = List[Owned[P5NatDirect]]()
    kids2.append(Owned(P5NatDirect.num(10)))
    kids2.append(Owned(P5NatDirect.neg(Owned(P5NatDirect.num(3)))))
    kids2.append(Owned(P5NatDirect.num(5)))
    var u2 = P5NatDirect.seq(kids2^)

    var kids3 = List[Owned[P5NatDirect]]()
    kids3.append(Owned(P5NatDirect.num(10)))
    kids3.append(Owned(P5NatDirect.neg(Owned(P5NatDirect.num(4)))))
    kids3.append(Owned(P5NatDirect.num(5)))
    var u3 = P5NatDirect.seq(kids3^)

    var vis = P5NatDirectVis()
    borrowed_visit(u1, vis)
    assert_equal(len(vis.nums), 3)
    assert_equal(vis.nums[0], 10)
    assert_equal(vis.nums[1], 3)
    assert_equal(vis.nums[2], 5)
    assert_equal(bottom_up_fold(u1, P5NatDirectFold()), 12)  # 10 + (-3) + 5
    assert_equal(stateful_fold(u1, P5NatDirectStateful(), 0), 28)  # 10 + (3 + 10) + 5
    assert_true(structural_eq(u1, u2))
    assert_false(structural_eq(u1, u3))
    assert_equal(structural_hash(u1), structural_hash(u2))
    assert_true(structural_hash(u1) != structural_hash(u3))

    var mb = P5NatDirectMutBump(10)
    mut_visit(u1, mb)  # nums become 20, 13, 15
    assert_equal(bottom_up_fold(u1, P5NatDirectFold()), 22)  # 20 + (-13) + 15
    var mrw = P5NatDirectMutRw()
    mut_rewrite(u1, mrw)  # neg(13) -> num(-13)
    assert_equal(bottom_up_fold(u1, P5NatDirectFold()), 22)
    assert_equal(u1.get[2]()[1].deref().tag(), 0)
    assert_equal(u1.get[2]()[1].deref().get[0](), -13)

    # 50,000-deep native union direct-handle teardown
    var deep_u = Owned(P5NatDirect.num(7))
    for _ in range(depth):
        deep_u = Owned(P5NatDirect.neg(deep_u^))
    assert_equal(bottom_up_fold(deep_u.deref(), P5NatDirectFold()), 7)
    _ = deep_u^

    # 5. Direct-case ConsumableInductive (Cases[Int, Owned[Self], List[Owned[Self]]]) with consume_fold
    var dc_kids = List[Owned[P5DirectConsume]]()
    dc_kids.append(Owned(P5DirectConsume(20)))
    dc_kids.append(Owned(P5DirectConsume(Owned(P5DirectConsume(8)))))
    dc_kids.append(Owned(P5DirectConsume(30)))
    var dc = P5DirectConsume(dc_kids^)
    assert_equal(consume_fold(dc^, P5DirectConsumeFold()), 42)  # 20 + (-8) + 30


# ----------------------------------------------------------------- Pass 6 fixtures & regression tests

@fieldwise_init
struct P6OuterRes(Movable):
    var res: Result[Owned[P6OuterRes], Int]
    var tok: ExtDropToken


@fieldwise_init
struct P6Num(Copyable, Equatable):
    var v: Int


@fieldwise_init
struct P6If[A: Value, B: Value](Movable):
    var cond: Self.A
    var then: Self.B
    var other: Self.B


@fieldwise_init
struct P6Arr[R: Value](Movable):
    var pair: Array[Self.R, 2]
    var empty: Array[Self.R, 0]


struct P6MultiData(Data):
    comptime Layer[R: Value] = Cases[P6Num, P6If[R, R], P6Arr[R]]


comptime P6MNode = Node[P6MultiData]
comptime P6MOwned = OwnedNode[P6MultiData]


struct P6MultiLayered(LayeredInductive, Movable):
    comptime Of = P6MultiData
    comptime Cases = P6MultiData.Layer[Indirect[P6MultiLayered]]
    comptime Child = Indirect[P6MultiLayered]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


struct P6MoveCtx(Movable, Deinitable):
    var bias: Int

    def __init__(out self, bias: Int):
        self.bias = bias


struct P6ChoiceData(Data):
    comptime Layer[R: Value] = Cases[P6Num, ExtZero]


def _p6_guard_num_ctx(n: P6Num, ctx: Int) -> Bool:
    return n.v > ctx


def _p6_clause_num_hi(n: P6Num, ctx: Int) -> Int:
    return n.v + ctx * 10


def _p6_clause_num_lo(n: P6Num, ctx: Int) -> Int:
    return n.v


def _p6_guard_if_next(c: P6If[Int, P6MNode], ctx: P6MoveCtx) -> Bool:
    return c.cond + ctx.bias > 10


def _p6_clause_if_next(c: P6If[Int, P6MNode], ctx: P6MoveCtx) -> Next[P6MNode]:
    return Next(c.then)


def _p6_clause_if_all(c: P6If[Int, Int], ctx: P6MoveCtx) -> Int:
    return c.cond + c.then + c.other + ctx.bias


def _p6_guard_3(a: P6Num, b: Int, c: ExtZero) -> Bool:
    return a.v + b > 10


def _p6_clause_3_hi(a: P6Num, b: Int, c: ExtZero) -> Int:
    return (a.v + b) * 10


def _p6_clause_3_lo(a: P6MOwned, b: Optional[Int], c: Choice[P6ChoiceData]) -> Int:
    return -1


# Direct Optional[Child], Array[Child, 2], Array[Child, 0] cases
struct P6DirectOptArr(MutInductiveUnion, ConsumableInductive, Movable):
    comptime Cases = Cases[
        Int,
        Optional[Owned[P6DirectOptArr]],
        Array[Owned[P6DirectOptArr], 2],
        Array[Owned[P6DirectOptArr], 0],
    ]
    comptime Child = Owned[P6DirectOptArr]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)

    def get_mut[o: MutOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project_mut[i](self)

    def take_case[i: Int](deinit self) -> Self.Cases.Case[i]:
        return Self.Cases.take[i](self._value^)


struct P6DOAFold(FoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) -> Int:
        comptime if C == Int:
            return rebind[Int](payload)
        var total = 0
        for i in range(len(children)):
            total += children[i]
        return total


struct P6DOAConsume(ConsumeFoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, var payload: C, var children: List[Int]) -> Int:
        comptime if C == Int:
            return rebind_var[Int](payload^)
        var total = 0
        for i in range(len(children)):
            total += children[i]
        return total


struct P6DOAMutBump(MutVisitor):
    def __init__(out self):
        pass

    def visit[C: Value](mut self, mut payload: C):
        comptime if C == Int:
            rebind[Int](payload) += 1


struct P6DOAMutRw(MutRewriteHandler):
    comptime Target = P6DirectOptArr

    def __init__(out self):
        pass

    def rewrite[C: Value](mut self, mut payload: C) -> Optional[P6DirectOptArr]:
        comptime if C == Optional[Owned[P6DirectOptArr]]:
            ref opt = rebind[Optional[Owned[P6DirectOptArr]]](payload)
            if not opt:
                return Optional(P6DirectOptArr(99))
        return None


# Zero-sized payload + Optional/Array direct ReclaimQueue.reclaim in native union
union P6ZeroPayU(MutInductiveUnion, Reclaimable):
    comptime Cases = Cases[ExtZero, Optional[Owned[P6ZeroPayU]], Array[Owned[P6ZeroPayU], 2]]
    comptime Child = Owned[P6ZeroPayU]
    case unit(ExtZero)
    case opt(Optional[Owned[P6ZeroPayU]])
    case pair(Array[Owned[P6ZeroPayU], 2])

    def tag(self) -> Int:
        match self:
            case .unit(_):
                return 0
            case .opt(_):
                return 1
            case .pair(_):
                return 2

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        comptime if i == 0:
            match self:
                case .unit(ref v):
                    return Self.Cases.project_payload[i](self, v)
                case _:
                    abort()
        elif i == 1:
            match self:
                case .opt(ref v):
                    return Self.Cases.project_payload[i](self, v)
                case _:
                    abort()
        else:
            match self:
                case .pair(ref v):
                    return Self.Cases.project_payload[i](self, v)
                case _:
                    abort()

    def get_mut[o: MutOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        comptime if i == 0:
            match self:
                case .unit(ref v):
                    return Self.Cases.project_payload_mut[o, i](v)
                case _:
                    abort()
        elif i == 1:
            match self:
                case .opt(ref v):
                    return Self.Cases.project_payload_mut[o, i](v)
                case _:
                    abort()
        else:
            match self:
                case .pair(ref v):
                    return Self.Cases.project_payload_mut[o, i](v)
                case _:
                    abort()

    def reclaim_children(mut self, mut queue: ReclaimQueue):
        match self:
            case .unit(_):
                pass
            case .opt(ref v):
                queue.reclaim(v)
            case .pair(ref v):
                queue.reclaim(v)


struct P6CountAll(FoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) -> Int:
        var total = 1
        for i in range(len(children)):
            total += children[i]
        return total


# 30-level shared Indirect DAG with direct Array[Indirect[Self], 2] & Int cases
struct P6DirectDag(InductiveUnion, Movable):
    comptime Cases = Cases[Int, Array[Indirect[P6DirectDag], 2]]
    comptime Child = Indirect[P6DirectDag]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


struct P6DagSum(FoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[Int, _]) -> Int:
        comptime if C == Int:
            return rebind[Int](payload)
        return children[0] + children[1]


struct P6DagStateSum(StatefulFoldHandler):
    comptime Result = Int
    comptime State = Int

    def __init__(out self):
        pass

    def state_key(self, state: Int) -> UInt64:
        return UInt64(state)

    def fold[C: Value](mut self, ref payload: C, state: Int, children: Span[Int, _]) -> Int:
        comptime if C == Int:
            return rebind[Int](payload) + state
        return children[0] + children[1]


struct P6DagVis(BorrowVisitor):
    var count: Int

    def __init__(out self):
        self.count = 0

    def visit[C: Value](mut self, ref payload: C):
        self.count += 1


# 64-byte aligned SIMD Result + tracked copyable State error unwind
struct P6VecFold(FoldHandler):
    comptime Result = SIMD[DType.float64, 8]

    def __init__(out self):
        pass

    def fold[C: Value](
        mut self, ref payload: C, children: Span[SIMD[DType.float64, 8], _]
    ) -> SIMD[DType.float64, 8]:
        comptime if C == P6Num:
            return SIMD[DType.float64, 8](Float64(rebind[P6Num](payload).v))
        var acc = SIMD[DType.float64, 8](0.0)
        for i in range(len(children)):
            acc += children[i]
        return acc


struct P6TrackedState(Copyable, Movable, Deinitable):
    var depth: Int
    var live: Pointer[Int, MutUntrackedOrigin]

    def __init__(out self, depth: Int, live: Pointer[Int, MutUntrackedOrigin]):
        self.depth = depth
        self.live = live
        live[] += 1

    def __init__(out self, *, copy: Self):
        self.depth = copy.depth
        self.live = copy.live
        self.live[] += 1

    def __deinit__(deinit self):
        self.live[] -= 1


struct P6TrackedStateful(StatefulFoldHandler):
    comptime Result = Int
    comptime State = P6TrackedState
    comptime Error = ExtErr
    var fail_on: Int

    def __init__(out self, fail_on: Int):
        self.fail_on = fail_on

    def state_key(self, state: P6TrackedState) -> UInt64:
        return UInt64(state.depth)

    def child_state[C: Value](
        self, ref payload: C, state: P6TrackedState, index: Int
    ) raises ExtErr -> P6TrackedState:
        return P6TrackedState(state.depth + 1, state.live)

    def fold[C: Value](
        mut self, ref payload: C, state: P6TrackedState, children: Span[Int, _]
    ) raises ExtErr -> Int:
        comptime if C == P6Num:
            var v = rebind[P6Num](payload).v
            if v == self.fail_on:
                raise ExtErr(v)
            return v + state.depth
        var total = 0
        for i in range(len(children)):
            total += children[i]
        return total


struct P6FailGraph(GraphView):
    comptime Node = Int
    comptime Error = ExtErr
    var fail_node: Int

    def __init__(out self, fail_node: Int):
        self.fail_node = fail_node

    def node_key(self, node: Int) -> UInt64:
        return UInt64(node)

    def child_count(self, node: Int) raises ExtErr -> Int:
        if node == self.fail_node:
            raise ExtErr(node)
        return 1 if node > 0 else 0

    def child(self, node: Int, index: Int) raises ExtErr -> Int:
        return node - 1


struct P6TrackedGraphFold(GraphFoldHandler):
    comptime Node = Int
    comptime Result = Int
    comptime State = P6TrackedState
    comptime Error = ExtErr

    def __init__(out self):
        pass

    def state_key(self, state: P6TrackedState) -> UInt64:
        return UInt64(state.depth)

    def child_state(
        self, node: Int, state: P6TrackedState, index: Int, child: Int
    ) raises ExtErr -> P6TrackedState:
        return P6TrackedState(state.depth + 1, state.live)

    def fold(mut self, node: Int, state: P6TrackedState, children: Span[Int, _]) raises ExtErr -> Int:
        return state.depth + (children[0] if len(children) > 0 else 0)


struct P6Big17Bump(MutVisitor):
    def __init__(out self):
        pass

    def visit[C: Value](mut self, mut payload: C):
        comptime if C == B0:
            rebind[B0](payload).v += 10


struct P6Big17Rw(MutRewriteHandler):
    comptime Target = Big17Owned

    def __init__(out self):
        pass

    def rewrite[C: Value](mut self, mut payload: C) -> Optional[Big17Owned]:
        comptime if C == B16[Big17Owned]:
            ref w = rebind[B16[Big17Owned]](payload)
            if w.inner.isa[B0]():
                return Optional(Big17Owned(B0(w.inner[B0].v + 1)))
        return None


struct P6Big17Consume(ConsumeFoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, var payload: C, var children: List[Int]) -> Int:
        comptime if C == B0:
            return rebind_var[B0](payload^).v
        elif C == B16[Big17Owned]:
            return children[0] + 1
        return 0


def test_pass6_sum_admission_and_stress_coverage() raises:
    # 1. 50,000-deep Result[Owned[P6OuterRes], Int] iterative teardown
    var d = 0
    var dp = Pointer(to=d).unsafe_origin_cast[MutUntrackedOrigin]()
    comptime depth = 50_000
    var cur = Owned(P6OuterRes(Err(0), ExtDropToken(0, dp)))
    for i in range(1, depth + 1):
        cur = Owned(P6OuterRes(Ok(cur^), ExtDropToken(i, dp)))
    assert_equal(d, 0)
    _ = cur^
    assert_equal(d, depth + 1)

    # 2. Direct Optional[Owned], Array[Owned, 2], Array[Owned, 0] cases across all Tier 1 algorithms
    var a1: Array[Owned[P6DirectOptArr], 2] = [
        Owned(P6DirectOptArr(Optional(Owned(P6DirectOptArr(10))))),
        Owned(P6DirectOptArr(Optional[Owned[P6DirectOptArr]](None))),
    ]
    var a2: Array[Owned[P6DirectOptArr], 2] = [
        Owned(P6DirectOptArr(Optional(Owned(P6DirectOptArr(10))))),
        Owned(P6DirectOptArr(Optional[Owned[P6DirectOptArr]](None))),
    ]
    var doa1 = P6DirectOptArr(a1^)
    var doa2 = P6DirectOptArr(a2^)
    var doa_empty = P6DirectOptArr(Array[Owned[P6DirectOptArr], 0](uninitialized=True))
    assert_true(structural_eq(doa1, doa2))
    assert_equal(structural_hash(doa1), structural_hash(doa2))
    assert_equal(bottom_up_fold(doa1, P6DOAFold()), 10)
    assert_equal(bottom_up_fold(doa_empty, P6DOAFold()), 0)
    assert_true(structural_eq(doa_empty, P6DirectOptArr(Array[Owned[P6DirectOptArr], 0](uninitialized=True))))
    assert_equal(
        structural_hash(doa_empty),
        structural_hash(P6DirectOptArr(Array[Owned[P6DirectOptArr], 0](uninitialized=True))),
    )
    var doa_vis = P6DOAMutBump()
    mut_visit(doa1, doa_vis)
    var doa_rw = P6DOAMutRw()
    mut_rewrite(doa1, doa_rw)
    assert_equal(consume_fold(doa1^, P6DOAConsume()), 110)

    # 3. 30-level shared Indirect DAG with direct Array[Indirect[Self], 2] & Int cases
    var da = Indirect(P6DirectDag(1))
    var db = Indirect(P6DirectDag(1))
    for _ in range(30):
        var pa: Array[Indirect[P6DirectDag], 2] = [da, da]
        var pb: Array[Indirect[P6DirectDag], 2] = [db, db]
        da = Indirect(P6DirectDag(pa^))
        db = Indirect(P6DirectDag(pb^))
    assert_true(structural_eq(da.deref(), db.deref()))
    assert_equal(structural_hash(da.deref()), structural_hash(db.deref()))
    var dsc = GraphScratch[Int](64)
    assert_equal(bottom_up_fold_memoized(da.deref(), P6DagSum(), dsc), 1_073_741_824)
    assert_equal(stateful_fold_memoized(da.deref(), P6DagStateSum(), 0), 1_073_741_824)
    var dv = P6DagVis()
    borrowed_visit_memoized(da.deref(), dv)
    assert_equal(dv.count, 31)

    # 4. Zero-sized payload in native union + Indirect[ExtZero] + 50,000-deep Optional[Owned[P6ZeroPayU]]
    var z_arr: Array[Owned[P6ZeroPayU], 2] = [
        Owned(P6ZeroPayU.unit(ExtZero())),
        Owned(P6ZeroPayU.opt(Optional(Owned(P6ZeroPayU.unit(ExtZero()))))),
    ]
    var zp = P6ZeroPayU.pair(z_arr^)
    assert_equal(bottom_up_fold(zp, P6CountAll()), 4)
    assert_true(structural_eq(zp, zp))
    _ = structural_hash(zp)
    var iz = Indirect(ExtZero())
    var iz2 = iz.copy()
    assert_true(iz.shared() and (iz is iz2) and iz.deref() == ExtZero())
    _ = iz^
    assert_false(iz2.shared())
    _ = iz2^
    var deep_z = Owned(P6ZeroPayU.unit(ExtZero()))
    for _ in range(depth):
        deep_z = Owned(P6ZeroPayU.opt(Optional(deep_z^)))
    _ = deep_z^

    # 5. Move-only context + Next guard (accept & decline) + CustomLayered partial fold + OwnedNode raw/folded + 3-tuple match
    var mctx = P6MoveCtx(5)
    var e1: P6MNode = P6If[P6MNode, P6MNode](P6Num(10), P6Num(42), P6Num(99))
    var e2: P6MNode = P6If[P6MNode, P6MNode](P6Num(0), P6Num(42), P6Num(99))
    assert_equal(
        fp.match(
            e1,
            lambda (l: P6Num, ctx: P6MoveCtx) -> Int: l.v + ctx.bias,
            fp.when[_p6_guard_if_next, _p6_clause_if_next],
            _p6_clause_if_all,
            lambda (a: P6Arr[Int], ctx: P6MoveCtx) -> Int: a.pair[0] + a.pair[1],
            context=mctx,
        ),
        47,
    )
    assert_equal(
        fp.match(
            e2,
            lambda (l: P6Num, ctx: P6MoveCtx) -> Int: l.v + ctx.bias,
            fp.when[_p6_guard_if_next, _p6_clause_if_next],
            _p6_clause_if_all,
            lambda (a: P6Arr[Int], ctx: P6MoveCtx) -> Int: a.pair[0] + a.pair[1],
            context=mctx,
        ),
        161,
    )

    var ml = P6MultiLayered(
        P6If[Indirect[P6MultiLayered], Indirect[P6MultiLayered]](
            Indirect(P6MultiLayered(P6Num(5))),
            Indirect(P6MultiLayered(P6Num(10))),
            Indirect(P6MultiLayered(P6Num(2))),
        )
    )
    assert_equal(
        fp.match(
            ml,
            fp.when[_p6_guard_num_ctx, _p6_clause_num_hi],
            _p6_clause_num_lo,
            lambda (c: P6If[Int, Indirect[P6MultiLayered]], ctx: Int) -> Int: c.cond + ctx,
            lambda (a: P6Arr[Int], ctx: Int) -> Int: a.pair[0] + a.pair[1],
            context=3,
        ),
        38,
    )

    var mo: P6MOwned = P6If[P6MOwned, P6MOwned](P6Num(5), P6Num(10), P6Num(2))
    assert_equal(
        fp.match(
            mo,
            fp.when[_p6_guard_num_ctx, _p6_clause_num_hi],
            _p6_clause_num_lo,
            lambda (c: P6If[P6MOwned, P6MOwned], ctx: Int) -> Int: c.then[P6Num].v + ctx,
            lambda (a: P6Arr[Int], ctx: Int) -> Int: a.pair[0] + a.pair[1],
            context=3,
        ),
        13,
    )

    var ch1: Choice[P6ChoiceData] = P6Num(7)
    assert_equal(
        fp.match(
            ch1,
            lambda (l: P6Num, ctx: P6MoveCtx) -> Int: l.v + ctx.bias,
            lambda (z: ExtZero, ctx: P6MoveCtx) -> Int: ctx.bias,
            context=mctx,
        ),
        12,
    )
    var res_ok: Result[Int, String] = Ok(8)
    assert_equal(
        fp.match(
            res_ok,
            lambda (o: Ok[Int], ctx: P6MoveCtx) -> Int: o.value + ctx.bias,
            lambda (e: Err[String], ctx: P6MoveCtx) -> Int: -ctx.bias,
            context=mctx,
        ),
        13,
    )
    var opt_v = Optional[Int](9)
    assert_equal(
        fp.match(
            opt_v,
            lambda (v: Int, ctx: P6MoveCtx) -> Int: v + ctx.bias,
            lambda (n: NoneType, ctx: P6MoveCtx) -> Int: 0,
            context=mctx,
        ),
        14,
    )
    var s0: P6MOwned = P6Num(8)
    var s1 = Optional[Int](5)
    var s2: Choice[P6ChoiceData] = ExtZero()
    assert_equal(fp.match((s0^, s1, s2^), fp.when[_p6_guard_3, _p6_clause_3_hi], _p6_clause_3_lo), 130)

    # 6. fp.rewrite on Node[P6MultiData] with Array[Node, 2] & Array[Node, 0] + 64-byte SIMD Result
    var mn_arr: P6MNode = P6Arr[P6MNode]([P6MNode(P6Num(1)), P6MNode(P6Num(2))], Array[P6MNode, 0](uninitialized=True))
    var mn_unch = fp.rewrite(
        mn_arr,
        fp.when[lambda (n: P6Num) -> Bool: n.v > 99, lambda (n: P6Num) -> P6MNode: P6MNode(P6Num(0))],
    )
    assert_true(mn_unch is mn_arr)
    var mn_chg = fp.rewrite(mn_arr, lambda (n: P6Num) -> P6MNode: P6MNode(P6Num(n.v * 10)))
    assert_equal(mn_chg[P6Arr[P6MNode]].pair[0][P6Num].v, 10)
    assert_equal(mn_chg[P6Arr[P6MNode]].pair[1][P6Num].v, 20)
    assert_true(bottom_up_fold_memoized(mn_arr, P6VecFold()) == SIMD[DType.float64, 8](3.0))
    var vm = fp.match(
        mn_arr,
        lambda (n: P6Num) -> SIMD[DType.float64, 8]: SIMD[DType.float64, 8](Float64(n.v)),
        lambda (c: P6If[SIMD[DType.float64, 8], SIMD[DType.float64, 8]]) -> SIMD[DType.float64, 8]: c.then + c.other,
        lambda (a: P6Arr[SIMD[DType.float64, 8]]) -> SIMD[DType.float64, 8]: a.pair[0] + a.pair[1],
    )
    assert_true(vm == SIMD[DType.float64, 8](3.0))

    # 7. 17-ctor OwnedNode & Node across mut_visit, freeze, to_owned, mut_rewrite, consume_fold
    var o17: Big17Owned = B16[Big17Owned](B16[Big17Owned](B0(5)))
    var b17v = P6Big17Bump()
    mut_visit(o17, b17v)
    var n17 = freeze(o17^)
    var o17_2 = to_owned(n17)
    var b17rw = P6Big17Rw()
    mut_rewrite(o17_2, b17rw)
    assert_true(o17_2.isa[B0]())
    assert_equal(consume_fold(o17_2^, P6Big17Consume()), 17)

    # 8. TrackedState error-unwind live == 0 in stateful_fold & dag_fold_memoized
    var live = 0
    var lp = Pointer(to=live).unsafe_origin_cast[MutUntrackedOrigin]()
    var bad_tree: P6MNode = P6Arr[P6MNode](
        [P6MNode(P6Num(1)), P6MNode(P6Num(99))], Array[P6MNode, 0](uninitialized=True)
    )
    var caught = 0
    try:
        var st0 = P6TrackedState(0, lp)
        _ = stateful_fold(bad_tree, P6TrackedStateful(99), st0)
    except e:
        caught = e.code
    assert_equal(caught, 99)
    assert_equal(live, 0)

    var sc = GraphScratch[Int](64)
    var caught2 = 0
    try:
        var st1 = P6TrackedState(0, lp)
        var tgf = P6TrackedGraphFold()
        _ = dag_fold_memoized(P6FailGraph(2), 5, tgf, st1, sc)
    except e:
        caught2 = e.code
    assert_equal(caught2, 2)
    assert_equal(live, 0)


def main() raises:
    test_track_a_array_and_dag_eq_hash()
    test_track_b_native_union_scratch_stateful_cycle()
    test_track_c_layered_match_owned_node_and_rewrite()
    test_track_d_unique_ownership_algorithms()
    test_track_e_mutually_recursive_teardown()
    test_pass2_bugs_and_edge_cases()
    test_pass3_reclaim_visit_and_alignment()
    test_pass4_direct_container_move_and_edges()
    test_pass5_next_memo_and_direct_cases()
    test_pass6_sum_admission_and_stress_coverage()
