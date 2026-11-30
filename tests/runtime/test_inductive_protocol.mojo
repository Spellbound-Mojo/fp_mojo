"""Two-tier `InductiveUnion` across `Node`, `Indirect` sums, `Owned` trees, errors, and `structural_eq`."""
from std.testing import assert_equal, assert_false, assert_true
import fp
from fp.adt import (
    BorrowVisitor,
    Cases,
    ChildHandle,
    Choice,
    Data,
    FoldHandler,
    Identifiable,
    Indirect,
    InductiveUnion,
    LayeredInductive,
    Node,
    Owned,
    SumView,
    Value,
    borrowed_visit,
    bottom_up_fold,
    bottom_up_fold_memoized,
    bottom_up_fold_memoized_mut,
    bottom_up_fold_mut,
    structural_eq,
)
from fp.adt._memo import _MemoTable
from fp.data import Both, Break, Continue, ControlFlow, Err, Ior, Left, Ok, Result, Right
from fp.matching import Next


# ----------------------------------------------------------------- shared move-only payload

struct ProtoMovePayload(Movable, Deinitable):
    var tag: Int

    def __init__(out self, tag: Int):
        self.tag = tag


# ----------------------------------------------------------------- Rep 1: compact Node[ProtoExpr]

@fieldwise_init
struct ProtoNLit(Copyable):
    var value: Int


@fieldwise_init
struct ProtoNAdd[R: Value](Movable):
    var left: Self.R
    var right: Self.R


@fieldwise_init
struct ProtoNSeq[R: Value](Movable):
    var items: List[Self.R]


@fieldwise_init
struct ProtoNOpt[R: Value](Movable):
    var item: Optional[Self.R]


@fieldwise_init
struct ProtoNMove[R: Value](Movable):
    var child: Self.R
    var payload: ProtoMovePayload


struct ProtoExpr(Data):
    comptime Layer[R: Value] = Cases[
        ProtoNLit, ProtoNAdd[R], ProtoNSeq[R], ProtoNOpt[R], ProtoNMove[R]
    ]


comptime PNode = Node[ProtoExpr]


# ----------------------------------------------------------------- Rep 2: zero-unsafe inline InductiveUnion + Indirect[Self]

@fieldwise_init
struct PlainLit(Copyable):
    var value: Int


@fieldwise_init
struct PlainAdd(Movable):
    var left: Indirect[PlainExpr]
    var right: Indirect[PlainExpr]


@fieldwise_init
struct PlainSeq(Movable):
    var items: List[Indirect[PlainExpr]]


@fieldwise_init
struct PlainOpt(Movable):
    var item: Optional[Indirect[PlainExpr]]


@fieldwise_init
struct PlainMove(Movable):
    var child: Indirect[PlainExpr]
    var payload: ProtoMovePayload


struct PlainExpr(InductiveUnion, Movable):
    """Non-Layer[R], move-only inline InductiveUnion using zero unsafe code."""

    comptime Cases = Cases[PlainLit, PlainAdd, PlainSeq, PlainOpt, PlainMove]
    comptime Child = Indirect[PlainExpr]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def __deinit__(deinit self):
        pass

    @always_inline
    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    @always_inline
    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


# ----------------------------------------------------------------- Rep 3: uniquely-owned move-only Owned[Self] tree

@fieldwise_init
struct OwnedLit(Copyable):
    var value: Int


@fieldwise_init
struct OwnedAdd(Movable):
    var left: Owned[OwnedExpr]
    var right: Owned[OwnedExpr]


@fieldwise_init
struct OwnedMove(Movable):
    var child: Owned[OwnedExpr]
    var payload: ProtoMovePayload


struct OwnedExpr(InductiveUnion, Movable):
    """Uniquely-owned move-only recursive tree: neither Self nor Child is Copyable."""

    comptime Cases = Cases[OwnedLit, OwnedAdd, OwnedMove]
    comptime Child = Owned[OwnedExpr]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def __deinit__(deinit self):
        pass

    @always_inline
    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    @always_inline
    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


# ----------------------------------------------------------------- Indirect & Owned iterative teardown targets

struct DropPayload(Movable, Deinitable):
    var id: Int
    var label: String
    var drops: Pointer[Int, MutUntrackedOrigin]

    def __init__(out self, id: Int, drops: Pointer[Int, MutUntrackedOrigin]):
        self.id = id
        self.label = String("drop-", id)
        self.drops = drops

    def __deinit__(deinit self):
        if self.label == String("drop-", self.id):
            self.drops[] += 1


struct RawIndirectNode(Movable):
    var payload: DropPayload
    var left: Optional[Indirect[RawIndirectNode]]
    var right: Optional[Indirect[RawIndirectNode]]

    def __init__(
        out self,
        var payload: DropPayload,
        var left: Optional[Indirect[RawIndirectNode]],
        var right: Optional[Indirect[RawIndirectNode]],
    ):
        self.payload = payload^
        self.left = left^
        self.right = right^

    def __deinit__(deinit self):
        pass


@fieldwise_init
struct PlainDropLeaf(Movable):
    var payload: DropPayload


@fieldwise_init
struct PlainDropAdd(Movable):
    var left: Indirect[PlainDropSum]
    var right: Indirect[PlainDropSum]
    var payload: DropPayload


struct PlainDropSum(InductiveUnion, Movable):
    comptime Cases = Cases[PlainDropLeaf, PlainDropAdd]
    comptime Child = Indirect[PlainDropSum]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def __deinit__(deinit self):
        pass

    @always_inline
    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    @always_inline
    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


struct RawOwnedNode(Movable):
    var payload: DropPayload
    var next: Optional[Owned[RawOwnedNode]]

    def __init__(
        out self,
        var payload: DropPayload,
        var next: Optional[Owned[RawOwnedNode]],
    ):
        self.payload = payload^
        self.next = next^

    def __deinit__(deinit self):
        pass


@fieldwise_init
struct OwnedDropLeaf(Movable):
    var payload: DropPayload


@fieldwise_init
struct OwnedDropStep(Movable):
    var child: Owned[OwnedDropSum]
    var payload: DropPayload


struct OwnedDropSum(InductiveUnion, Movable):
    comptime Cases = Cases[OwnedDropLeaf, OwnedDropStep]
    comptime Child = Owned[OwnedDropSum]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def __deinit__(deinit self):
        pass

    @always_inline
    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    @always_inline
    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


# ----------------------------------------------------------------- Equatable trees for structural_eq

@fieldwise_init
struct EqNLit(Copyable):
    var value: Int
    var name: String


@fieldwise_init
struct EqNAdd[R: Value](Movable):
    var left: Self.R
    var right: Self.R


@fieldwise_init
struct EqNSeq[R: Value](Movable):
    var items: List[Self.R]


@fieldwise_init
struct EqNOpt[R: Value](Movable):
    var item: Optional[Self.R]


struct EqData(Data):
    comptime Layer[R: Value] = Cases[EqNLit, EqNAdd[R], EqNSeq[R], EqNOpt[R]]


comptime EqNode = Node[EqData]


@fieldwise_init
struct EqPlainLit(Copyable):
    var value: Int
    var name: String


@fieldwise_init
struct EqPlainAdd(Movable):
    var left: Indirect[EqPlainExpr]
    var right: Indirect[EqPlainExpr]


@fieldwise_init
struct EqPlainOpt(Movable):
    var item: Optional[Indirect[EqPlainExpr]]


struct EqPlainExpr(InductiveUnion, Movable):
    comptime Cases = Cases[EqPlainLit, EqPlainAdd, EqPlainOpt]
    comptime Child = Indirect[EqPlainExpr]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def __deinit__(deinit self):
        pass

    @always_inline
    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    @always_inline
    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


@fieldwise_init
struct EqOwnedLit(Copyable):
    var value: Int
    var name: String


@fieldwise_init
struct EqOwnedAdd(Movable):
    var left: Owned[EqOwnedExpr]
    var right: Owned[EqOwnedExpr]


@fieldwise_init
struct EqOwnedOpt(Movable):
    var item: Optional[Owned[EqOwnedExpr]]


struct EqOwnedExpr(InductiveUnion, Movable):
    comptime Cases = Cases[EqOwnedLit, EqOwnedAdd, EqOwnedOpt]
    comptime Child = Owned[EqOwnedExpr]
    var _value: Self.Cases.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Self.Cases.Subject(value^)

    def __deinit__(deinit self):
        pass

    @always_inline
    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    @always_inline
    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


# ----------------------------------------------------------------- Choice & phantom edge case

@fieldwise_init
struct ProtoChoiceA(Copyable):
    var x: Int


@fieldwise_init
struct ProtoChoiceB(Movable):
    var payload: ProtoMovePayload


struct ProtoChoiceData(Data):
    comptime Layer[R: Value] = Cases[ProtoChoiceA, ProtoChoiceB]


@fieldwise_init
struct PhantomBox[R: Value](Copyable):
    var x: Int


struct PhantomData(Data):
    comptime Layer[R: Value] = Cases[PhantomBox[R]]


# ----------------------------------------------------------------- generic visitors, fold handlers & typed errors

struct EvalError(Copyable, Movable):
    var code: Int

    def __init__(out self, code: Int):
        self.code = code


struct TrackedFoldResult(Movable, Deinitable):
    """Move-only heap-owning fold result to verify non-Copyable folds and unwind cleanup."""

    var value: Int
    var label: String
    var drops: Pointer[Int, MutUntrackedOrigin]

    def __init__(out self, value: Int, drops: Pointer[Int, MutUntrackedOrigin]):
        self.value = value
        self.label = String("res-", value)
        self.drops = drops

    def __deinit__(deinit self):
        if self.label == String("res-", self.value):
            self.drops[] += 1


struct ProtoCounterVisitor(BorrowVisitor):
    var nodes: Int
    var order: List[Int]
    var move_sum: Int

    def __init__(out self):
        self.nodes = 0
        self.order = List[Int]()
        self.move_sum = 0

    def visit[C: Value](mut self, ref payload: C):
        self.nodes += 1
        comptime if C == ProtoNLit:
            self.order.append(rebind[ProtoNLit](payload).value)
        elif C == PlainLit:
            self.order.append(rebind[PlainLit](payload).value)
        elif C == OwnedLit:
            self.order.append(rebind[OwnedLit](payload).value)
        elif C == ProtoNMove[PNode]:
            self.move_sum += rebind[ProtoNMove[PNode]](payload).payload.tag
        elif C == PlainMove:
            self.move_sum += rebind[PlainMove](payload).payload.tag
        elif C == OwnedMove:
            self.move_sum += rebind[OwnedMove](payload).payload.tag


struct RaisingVisitor(BorrowVisitor):
    comptime Error = EvalError
    var visited: Int

    def __init__(out self):
        self.visited = 0

    def visit[C: Value](mut self, ref payload: C) raises Self.Error:
        self.visited += 1
        comptime if C == ProtoNLit:
            var v = rebind[ProtoNLit](payload).value
            if v < 0:
                raise EvalError(v)
        elif C == OwnedLit:
            var v = rebind[OwnedLit](payload).value
            if v < 0:
                raise EvalError(v)


struct ProtoIntEval(FoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[Self.Result, _]) -> Self.Result:
        comptime if C == ProtoNLit:
            return rebind[ProtoNLit](payload).value
        elif C == PlainLit:
            return rebind[PlainLit](payload).value
        elif C == OwnedLit:
            return rebind[OwnedLit](payload).value
        elif C == ProtoNAdd[PNode] or C == PlainAdd or C == OwnedAdd:
            return children[0] + children[1]
        elif C == ProtoNSeq[PNode] or C == PlainSeq:
            var acc = 0
            for item in children:
                acc += item
            return acc
        elif C == ProtoNOpt[PNode] or C == PlainOpt:
            return children[0] if len(children) == 1 else 0
        elif C == ProtoNMove[PNode]:
            return children[0] + rebind[ProtoNMove[PNode]](payload).payload.tag
        elif C == PlainMove:
            return children[0] + rebind[PlainMove](payload).payload.tag
        elif C == OwnedMove:
            return children[0] + rebind[OwnedMove](payload).payload.tag
        return 0


struct CountingEval(FoldHandler):
    """Stateful `mut self` fold handler — zero unsafe interior mutability required."""

    comptime Result = Int
    var calls: Int

    def __init__(out self):
        self.calls = 0

    def fold[C: Value](mut self, ref payload: C, children: Span[Self.Result, _]) -> Self.Result:
        self.calls += 1
        comptime if C == ProtoNLit:
            return rebind[ProtoNLit](payload).value
        elif C == PlainLit:
            return rebind[PlainLit](payload).value
        elif C == OwnedLit:
            return rebind[OwnedLit](payload).value
        elif C == ProtoNAdd[PNode] or C == PlainAdd or C == OwnedAdd:
            return children[0] + children[1]
        return 0


struct RaisingTrackedFold(FoldHandler):
    """Raising, stateful, move-only-result fold to test unwind cleanup and typed errors."""

    comptime Result = TrackedFoldResult
    comptime Error = EvalError
    var created: Int
    var drops: Pointer[Int, MutUntrackedOrigin]

    def __init__(out self, drops: Pointer[Int, MutUntrackedOrigin]):
        self.created = 0
        self.drops = drops

    def fold[C: Value](
        mut self, ref payload: C, children: Span[Self.Result, _]
    ) raises Self.Error -> Self.Result:
        comptime if C == ProtoNLit:
            var v = rebind[ProtoNLit](payload).value
            if v < 0:
                raise EvalError(v)
            self.created += 1
            return TrackedFoldResult(v, self.drops)
        elif C == OwnedLit:
            var v = rebind[OwnedLit](payload).value
            if v < 0:
                raise EvalError(v)
            self.created += 1
            return TrackedFoldResult(v, self.drops)
        elif C == ProtoNAdd[PNode] or C == OwnedAdd:
            var total = children[0].value + children[1].value
            self.created += 1
            return TrackedFoldResult(total, self.drops)
        self.created += 1
        return TrackedFoldResult(0, self.drops)


struct RaisingMemoEval(FoldHandler):
    comptime Result = Int
    comptime Error = EvalError
    var calls: Int

    def __init__(out self):
        self.calls = 0

    def fold[C: Value](
        mut self, ref payload: C, children: Span[Self.Result, _]
    ) raises Self.Error -> Self.Result:
        self.calls += 1
        comptime if C == ProtoNLit:
            var v = rebind[ProtoNLit](payload).value
            if v < 0:
                raise EvalError(v)
            return v
        elif C == ProtoNAdd[PNode]:
            return children[0] + children[1]
        return 0


struct ProtoNonZeroEval(FoldHandler):
    """Bool-result fold handler to verify O0/O3 Bool ABI across representations."""

    comptime Result = Bool

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[Self.Result, _]) -> Self.Result:
        comptime if C == ProtoNLit:
            return rebind[ProtoNLit](payload).value != 0
        elif C == PlainLit:
            return rebind[PlainLit](payload).value != 0
        elif C == OwnedLit:
            return rebind[OwnedLit](payload).value != 0
        elif C == ProtoNMove[PNode]:
            return children[0] and rebind[ProtoNMove[PNode]](payload).payload.tag != 0
        elif C == PlainMove:
            return children[0] and rebind[PlainMove](payload).payload.tag != 0
        elif C == OwnedMove:
            return children[0] and rebind[OwnedMove](payload).payload.tag != 0
        for item in children:
            if not item:
                return False
        return True


def sum_tag[S: SumView](ref value: S) -> Int:
    return value.tag()


def test_static_conformance() raises:
    comptime assert conforms_to(PNode, SumView)
    comptime assert conforms_to(PNode, ChildHandle)
    comptime assert conforms_to(PNode, Identifiable)
    comptime assert conforms_to(PNode, InductiveUnion)
    comptime assert conforms_to(PNode, LayeredInductive)

    comptime assert conforms_to(Choice[ProtoChoiceData], SumView)
    comptime assert not conforms_to(Choice[ProtoChoiceData], InductiveUnion)

    # Result, ControlFlow, and Ior all conform to SumView.
    comptime assert conforms_to(Result[Int, String], SumView)
    comptime assert conforms_to(Result[ProtoMovePayload, Int], SumView)
    comptime assert conforms_to(ControlFlow[Int, String], SumView)
    comptime assert conforms_to(Ior[Int, String], SumView)

    # Indirect is a pure smart pointer (not a SumView or InductiveUnion).
    comptime assert conforms_to(Indirect[Int], ChildHandle)
    comptime assert conforms_to(Indirect[Int], Identifiable)
    comptime assert not conforms_to(Indirect[Int], SumView)
    comptime assert not conforms_to(Indirect[Int], InductiveUnion)
    comptime assert conforms_to(Indirect[PlainExpr], ChildHandle)
    comptime assert conforms_to(Indirect[PlainExpr], Identifiable)
    comptime assert not conforms_to(Indirect[PlainExpr], SumView)

    # PlainExpr is a move-only inline InductiveUnion (no Copyable, no Layer[R]).
    comptime assert conforms_to(PlainExpr, SumView)
    comptime assert conforms_to(PlainExpr, InductiveUnion)
    comptime assert not conforms_to(PlainExpr, LayeredInductive)
    comptime assert not conforms_to(PlainExpr, Copyable)

    # OwnedExpr + Owned: completely non-copyable, non-Identifiable InductiveUnion!
    comptime assert conforms_to(Owned[OwnedExpr], ChildHandle)
    comptime assert not conforms_to(Owned[OwnedExpr], Copyable)
    comptime assert not conforms_to(Owned[OwnedExpr], Identifiable)
    comptime assert not conforms_to(Owned[OwnedExpr], SumView)
    comptime assert conforms_to(OwnedExpr, InductiveUnion)
    comptime assert not conforms_to(OwnedExpr, Copyable)


def test_three_representations() raises:
    # Rep 1: Node[ProtoExpr]
    var n_tree: PNode = ProtoNMove(
        PNode(ProtoNAdd(
            PNode(ProtoNSeq([PNode(ProtoNLit(1)), PNode(ProtoNLit(2)), PNode(ProtoNLit(3))])),
            PNode(ProtoNAdd(
                PNode(ProtoNOpt(Optional(PNode(ProtoNLit(4))))),
                PNode(ProtoNOpt[PNode](None)),
            )),
        )),
        ProtoMovePayload(10),
    )

    # Rep 2: stack-rooted move-only PlainExpr with Indirect[PlainExpr] children
    var p_tree = PlainExpr(PlainMove(
        Indirect(PlainExpr(PlainAdd(
            Indirect(PlainExpr(PlainSeq([
                Indirect(PlainExpr(PlainLit(1))),
                Indirect(PlainExpr(PlainLit(2))),
                Indirect(PlainExpr(PlainLit(3))),
            ]))),
            Indirect(PlainExpr(PlainAdd(
                Indirect(PlainExpr(PlainOpt(Optional(Indirect(PlainExpr(PlainLit(4))))))),
                Indirect(PlainExpr(PlainOpt(None))),
            ))),
        ))),
        ProtoMovePayload(10),
    ))

    # Rep 3: uniquely-owned move-only OwnedExpr with Owned[OwnedExpr] children
    var o_tree = OwnedExpr(OwnedMove(
        Owned(OwnedExpr(OwnedAdd(
            Owned(OwnedExpr(OwnedLit(6))),
            Owned(OwnedExpr(OwnedLit(4))),
        ))),
        ProtoMovePayload(10),
    ))

    var v1 = ProtoCounterVisitor()
    borrowed_visit(n_tree, v1)
    assert_equal(v1.nodes, 10)
    assert_equal(v1.move_sum, 10)
    assert_equal(len(v1.order), 4)
    assert_equal(v1.order[0], 1)
    assert_equal(v1.order[3], 4)

    var v2 = ProtoCounterVisitor()
    borrowed_visit(p_tree, v2)
    assert_equal(v2.nodes, 10)
    assert_equal(v2.move_sum, 10)
    assert_equal(len(v2.order), 4)
    assert_equal(v2.order[0], 1)
    assert_equal(v2.order[3], 4)

    var v3 = ProtoCounterVisitor()
    borrowed_visit(o_tree, v3)
    assert_equal(v3.nodes, 4)
    assert_equal(v3.move_sum, 10)
    assert_equal(len(v3.order), 2)
    assert_equal(v3.order[0], 6)
    assert_equal(v3.order[1], 4)

    assert_equal(bottom_up_fold(n_tree, ProtoIntEval()), 20)
    assert_equal(bottom_up_fold(p_tree, ProtoIntEval()), 20)
    assert_equal(bottom_up_fold(o_tree, ProtoIntEval()), 20)
    assert_true(bottom_up_fold(n_tree, ProtoNonZeroEval()))
    assert_true(bottom_up_fold(p_tree, ProtoNonZeroEval()))
    assert_true(bottom_up_fold(o_tree, ProtoNonZeroEval()))

    var n_zero: PNode = ProtoNAdd(PNode(ProtoNLit(1)), PNode(ProtoNLit(0)))
    var p_zero = PlainExpr(PlainAdd(Indirect(PlainExpr(PlainLit(1))), Indirect(PlainExpr(PlainLit(0)))))
    var o_zero = OwnedExpr(OwnedAdd(Owned(OwnedExpr(OwnedLit(1))), Owned(OwnedExpr(OwnedLit(0)))))
    assert_false(bottom_up_fold(n_zero, ProtoNonZeroEval()))
    assert_false(bottom_up_fold(p_zero, ProtoNonZeroEval()))
    assert_false(bottom_up_fold(o_zero, ProtoNonZeroEval()))

    # Identifiable + ChildHandle + __is__ on Indirect
    var h1 = Indirect(PlainExpr(PlainLit(7)))
    assert_false(h1.shared())
    var h2 = h1
    assert_true(h1.shared())
    assert_true(h1 is h2)
    assert_equal(h1.identity(), h2.identity())
    assert_equal(h1.deref().tag(), 0)

    # Owned.deref() and Owned.take() with move-only payloads
    var owned_m = Owned(ProtoMovePayload(77))
    assert_equal(owned_m.deref().tag, 77)
    var extracted = owned_m^.take()
    assert_equal(extracted.tag, 77)

    var owned_expr = Owned(OwnedExpr(OwnedLit(42)))
    assert_equal(owned_expr.deref().tag(), 0)
    var taken_expr = owned_expr^.take()
    assert_equal(taken_expr.get[0]().value, 42)


def test_stateful_and_memoized_dag_fold() raises:
    # Small diamond (depth=4): occurrence-wise visits 2^5 - 1 = 31; memoized visits 5.
    var n_small: PNode = ProtoNLit(1)
    var p_child = Indirect(PlainExpr(PlainLit(1)))
    for _ in range(3):
        n_small = ProtoNAdd(n_small, n_small)
        p_child = Indirect(PlainExpr(PlainAdd(p_child, p_child)))
    n_small = ProtoNAdd(n_small, n_small)
    var p_small = PlainExpr(PlainAdd(p_child, p_child))  # stack-allocated root!

    var e1 = CountingEval()
    var e2 = CountingEval()
    var e3 = CountingEval()
    var e4 = CountingEval()
    assert_equal(bottom_up_fold_mut(n_small, e1), 16)
    assert_equal(bottom_up_fold_memoized_mut(n_small, e2), 16)
    assert_equal(bottom_up_fold_mut(p_small, e3), 16)
    assert_equal(bottom_up_fold_memoized_mut(p_small, e4), 16)
    assert_equal(e1.calls, 31)
    assert_equal(e2.calls, 5)
    assert_equal(e3.calls, 31)
    assert_equal(e4.calls, 5)

    # Exponential diamond DAG (depth=30 -> 2^30 paths, 31 unique nodes) on BOTH Node and stack-rooted PlainExpr!
    var n_big: PNode = ProtoNLit(1)
    var p_big_child = Indirect(PlainExpr(PlainLit(1)))
    for _ in range(29):
        n_big = ProtoNAdd(n_big, n_big)
        p_big_child = Indirect(PlainExpr(PlainAdd(p_big_child, p_big_child)))
    n_big = ProtoNAdd(n_big, n_big)
    var p_big = PlainExpr(PlainAdd(p_big_child, p_big_child))

    var en = CountingEval()
    var ep = CountingEval()
    assert_equal(bottom_up_fold_memoized_mut(n_big, en), 1 << 30)
    assert_equal(bottom_up_fold_memoized_mut(p_big, ep), 1 << 30)
    assert_equal(en.calls, 31)
    assert_equal(ep.calls, 31)
    # Consuming memoized entry point also works for stateless handlers.
    assert_equal(bottom_up_fold_memoized(n_big, ProtoIntEval()), 1 << 30)


def test_typed_errors_and_unwind() raises:
    # Tree: Add(Add(Lit(10), Lit(20)), Add(Lit(-7), Lit(99)))
    var bad_n: PNode = ProtoNAdd(
        PNode(ProtoNAdd(PNode(ProtoNLit(10)), PNode(ProtoNLit(20)))),
        PNode(ProtoNAdd(PNode(ProtoNLit(-7)), PNode(ProtoNLit(99)))),
    )
    var bad_o = OwnedExpr(OwnedAdd(
        Owned(OwnedExpr(OwnedAdd(Owned(OwnedExpr(OwnedLit(10))), Owned(OwnedExpr(OwnedLit(20)))))),
        Owned(OwnedExpr(OwnedAdd(Owned(OwnedExpr(OwnedLit(-7))), Owned(OwnedExpr(OwnedLit(99)))))),
    ))

    # 1. Raising BorrowVisitor short-circuits before visiting Lit(99).
    var rv_n = RaisingVisitor()
    var caught_v_n = 0
    try:
        borrowed_visit(bad_n, rv_n)
    except e:
        caught_v_n = e.code
    assert_equal(caught_v_n, -7)
    # Pre-order: root Add, left Add, Lit(10), Lit(20), right Add, Lit(-7) -> 6 nodes (Lit(99) skipped).
    assert_equal(rv_n.visited, 6)

    var rv_o = RaisingVisitor()
    var caught_v_o = 0
    try:
        borrowed_visit(bad_o, rv_o)
    except e:
        caught_v_o = e.code
    assert_equal(caught_v_o, -7)
    assert_equal(rv_o.visited, 6)

    # 2. Raising move-only FoldHandler unwinds partial results cleanly (0 leaks under ASAN).
    var res_drops = 0
    var drops_ptr = Pointer(to=res_drops).unsafe_origin_cast[MutUntrackedOrigin]()
    var rf_n = RaisingTrackedFold(drops_ptr)
    var caught_f_n = 0
    try:
        _ = bottom_up_fold_mut(bad_n, rf_n)
    except e:
        caught_f_n = e.code
    assert_equal(caught_f_n, -7)
    # Lit(10), Lit(20), and left Add(30) were created before Lit(-7) raised; all 3 must be dropped.
    assert_equal(rf_n.created, 3)
    assert_equal(res_drops, 3)

    # Same on uniquely-owned move-only OwnedExpr tree, plus a non-raising success path!
    var res_drops_o = 0
    var drops_ptr_o = Pointer(to=res_drops_o).unsafe_origin_cast[MutUntrackedOrigin]()
    var rf_o = RaisingTrackedFold(drops_ptr_o)
    var caught_f_o = 0
    try:
        _ = bottom_up_fold_mut(bad_o, rf_o)
    except e:
        caught_f_o = e.code
    assert_equal(caught_f_o, -7)
    assert_equal(rf_o.created, 3)
    assert_equal(res_drops_o, 3)

    var good_o = OwnedExpr(OwnedAdd(Owned(OwnedExpr(OwnedLit(15))), Owned(OwnedExpr(OwnedLit(27)))))
    var ok_drops = 0
    var ok_ptr = Pointer(to=ok_drops).unsafe_origin_cast[MutUntrackedOrigin]()
    var rf_ok = RaisingTrackedFold(ok_ptr)
    var ok_val: Int
    try:
        var ok_res = bottom_up_fold_mut(good_o, rf_ok)
        ok_val = ok_res.value
    except e:
        ok_val = e.code
    assert_equal(ok_val, 42)
    assert_equal(rf_ok.created, 3)
    assert_equal(ok_drops, 3)

    # 3. Raising memoized fold on a shared DAG.
    var shared_ok: PNode = ProtoNAdd(PNode(ProtoNLit(3)), PNode(ProtoNLit(4)))
    var bad_dag: PNode = ProtoNAdd(
        PNode(ProtoNAdd(shared_ok, shared_ok)),
        PNode(ProtoNAdd(PNode(ProtoNLit(-9)), shared_ok)),
    )
    var rm = RaisingMemoEval()
    var caught_m = 0
    try:
        _ = bottom_up_fold_memoized_mut(bad_dag, rm)
    except e:
        caught_m = e.code
    assert_equal(caught_m, -9)
    # Lit(3), Lit(4), shared_ok Add (memoized for 2nd use!), left Add, then Lit(-9) raises -> 5 calls.
    assert_equal(rm.calls, 5)


def test_indirect_and_owned_iterative_destruction() raises:
    comptime depth = 100_000

    # 1. Deep repeated-child DAG of inline SumView inside Indirect (100,000 levels — stack-safe even at O0!)
    var drops_sum = 0
    var ptr_sum = Pointer(to=drops_sum).unsafe_origin_cast[MutUntrackedOrigin]()
    var cur_sum = Indirect(PlainDropSum(PlainDropLeaf(DropPayload(0, ptr_sum))))
    for i in range(1, depth + 1):
        cur_sum = Indirect(PlainDropSum(PlainDropAdd(cur_sum, cur_sum, DropPayload(i, ptr_sum))))
    assert_equal(drops_sum, 0)
    _ = cur_sum^
    assert_equal(drops_sum, depth + 1)

    # 2. Deep repeated-child DAG of a plain recursive struct (no SumView!) inside Indirect
    var drops_raw = 0
    var ptr_raw = Pointer(to=drops_raw).unsafe_origin_cast[MutUntrackedOrigin]()
    var cur_raw = Indirect(RawIndirectNode(DropPayload(0, ptr_raw), None, None))
    for i in range(1, depth + 1):
        cur_raw = Indirect(RawIndirectNode(DropPayload(i, ptr_raw), Optional(cur_raw), Optional(cur_raw)))
    assert_equal(drops_raw, 0)
    _ = cur_raw^
    assert_equal(drops_raw, depth + 1)

    # 3. Deep 100,000-level Owned[T] SumView chain (zero atomics, stack-safe even at O0!)
    var drops_os = 0
    var ptr_os = Pointer(to=drops_os).unsafe_origin_cast[MutUntrackedOrigin]()
    var cur_os = Owned(OwnedDropSum(OwnedDropLeaf(DropPayload(0, ptr_os))))
    for i in range(1, depth + 1):
        cur_os = Owned(OwnedDropSum(OwnedDropStep(cur_os^, DropPayload(i, ptr_os))))
    assert_equal(drops_os, 0)
    _ = cur_os^
    assert_equal(drops_os, depth + 1)

    # 4. Deep 100,000-level plain recursive struct inside Owned[T] (no SumView!)
    var drops_or = 0
    var ptr_or = Pointer(to=drops_or).unsafe_origin_cast[MutUntrackedOrigin]()
    var cur_or = Owned(RawOwnedNode(DropPayload(0, ptr_or), None))
    for i in range(1, depth + 1):
        cur_or = Owned(RawOwnedNode(DropPayload(i, ptr_or), Optional(cur_or^)))
    assert_equal(drops_or, 0)
    _ = cur_or^
    assert_equal(drops_or, depth + 1)


def test_structural_eq() raises:
    # 1. Node[EqData]: equal distinct trees, unequal payload/tag/List/Optional, and 2^30 shared diamond.
    var n1: EqNode = EqNAdd(
        EqNode(EqNSeq([EqNode(EqNLit(1, "a")), EqNode(EqNLit(2, "b"))])),
        EqNode(EqNOpt(Optional(EqNode(EqNLit(3, "c"))))),
    )
    var n2: EqNode = EqNAdd(
        EqNode(EqNSeq([EqNode(EqNLit(1, "a")), EqNode(EqNLit(2, "b"))])),
        EqNode(EqNOpt(Optional(EqNode(EqNLit(3, "c"))))),
    )
    var n_diff_str: EqNode = EqNAdd(
        EqNode(EqNSeq([EqNode(EqNLit(1, "a")), EqNode(EqNLit(2, "X"))])),
        EqNode(EqNOpt(Optional(EqNode(EqNLit(3, "c"))))),
    )
    var n_diff_len: EqNode = EqNAdd(
        EqNode(EqNSeq([EqNode(EqNLit(1, "a"))])),
        EqNode(EqNOpt(Optional(EqNode(EqNLit(3, "c"))))),
    )
    var n_diff_opt: EqNode = EqNAdd(
        EqNode(EqNSeq([EqNode(EqNLit(1, "a")), EqNode(EqNLit(2, "b"))])),
        EqNode(EqNOpt[EqNode](None)),
    )
    assert_true(structural_eq(n1, n1))
    assert_true(structural_eq(n1, n2))
    assert_false(structural_eq(n1, n_diff_str))
    assert_false(structural_eq(n1, n_diff_len))
    assert_false(structural_eq(n1, n_diff_opt))

    # 2^30-path shared diamond short-circuiting on both Node and stack-rooted Indirect sum!
    var ndag: EqNode = EqNLit(7, "leaf")
    var pdag_c = Indirect(EqPlainExpr(EqPlainLit(7, "leaf")))
    for _ in range(30):
        ndag = EqNAdd(ndag, ndag)
        pdag_c = Indirect(EqPlainExpr(EqPlainAdd(pdag_c, pdag_c)))
    var ndag_a: EqNode = EqNAdd(ndag, ndag)
    var ndag_b: EqNode = EqNAdd(ndag, ndag)
    assert_true(structural_eq(ndag_a, ndag_b))

    var pdag_a = EqPlainExpr(EqPlainAdd(pdag_c, pdag_c))
    var pdag_b = EqPlainExpr(EqPlainAdd(pdag_c, pdag_c))
    assert_true(structural_eq(pdag_a, pdag_b))
    var pdag_ne = EqPlainExpr(EqPlainAdd(pdag_c, Indirect(EqPlainExpr(EqPlainLit(8, "other")))))
    assert_false(structural_eq(pdag_a, pdag_ne))

    # 2. Uniquely-owned move-only Owned trees + 50,000-deep unshared chains (O(1) stack).
    var oa = EqOwnedExpr(EqOwnedAdd(
        Owned(EqOwnedExpr(EqOwnedLit(1, "x"))),
        Owned(EqOwnedExpr(EqOwnedLit(2, "y"))),
    ))
    var ob = EqOwnedExpr(EqOwnedAdd(
        Owned(EqOwnedExpr(EqOwnedLit(1, "x"))),
        Owned(EqOwnedExpr(EqOwnedLit(2, "y"))),
    ))
    var oc = EqOwnedExpr(EqOwnedAdd(
        Owned(EqOwnedExpr(EqOwnedLit(1, "x"))),
        Owned(EqOwnedExpr(EqOwnedLit(2, "z"))),
    ))
    assert_true(structural_eq(oa, ob))
    assert_false(structural_eq(oa, oc))

    comptime chain_depth = 50_000
    var ca = Owned(EqOwnedExpr(EqOwnedLit(1, "ok")))
    var cb = Owned(EqOwnedExpr(EqOwnedLit(1, "ok")))
    var cc = Owned(EqOwnedExpr(EqOwnedLit(2, "no")))
    for _ in range(chain_depth):
        ca = Owned(EqOwnedExpr(EqOwnedOpt(Optional(ca^))))
        cb = Owned(EqOwnedExpr(EqOwnedOpt(Optional(cb^))))
        cc = Owned(EqOwnedExpr(EqOwnedOpt(Optional(cc^))))
    assert_true(structural_eq(ca.deref(), cb.deref()))
    assert_false(structural_eq(ca.deref(), cc.deref()))


def test_sum_view_and_inline_match() raises:
    var c_a: Choice[ProtoChoiceData] = ProtoChoiceA(42)
    var c_b: Choice[ProtoChoiceData] = ProtoChoiceB(ProtoMovePayload(9))
    assert_equal(sum_tag(c_a), 0)
    assert_equal(sum_tag(c_b), 1)
    assert_equal(c_a.get[0]().x, 42)
    assert_equal(c_b.get[1]().payload.tag, 9)

    # Result, ControlFlow, and Ior as SumView + unified SumView matching
    var r_ok: Result[ProtoMovePayload, Int] = Ok(ProtoMovePayload(17))
    var r_err: Result[ProtoMovePayload, Int] = Err(99)
    assert_equal(sum_tag(r_ok), 0)
    assert_equal(sum_tag(r_err), 1)
    assert_equal(r_ok.get[0]().value.tag, 17)
    assert_equal(r_err.get[1]().value, 99)

    var cf_b: ControlFlow[Int, String] = Break(3)
    var cf_c: ControlFlow[Int, String] = Continue(String("go"))
    assert_equal(sum_tag(cf_b), 0)
    assert_equal(sum_tag(cf_c), 1)
    assert_equal(cf_b.get[0]().value, 3)
    assert_equal(cf_c.get[1]().value, "go")

    var ior_b: Ior[Int, String] = Both(4, String("both"))
    assert_equal(sum_tag(ior_b), 2)
    assert_equal(ior_b.get[2]().left, 4)
    assert_equal(ior_b.get[2]().right, "both")

    var matched_r = fp.match(
        r_ok,
        lambda (o: Ok[ProtoMovePayload]) -> Int: o.value.tag + 1,
        lambda (e: Err[Int]) -> Int: -e.value,
    )
    assert_equal(matched_r, 18)

    var matched_pair = fp.match(
        (r_ok^, cf_b^),
        lambda (o: Ok[ProtoMovePayload], b: Break[Int]) -> Int: o.value.tag + b.value,
        lambda (other: Result[ProtoMovePayload, Int], rest: ControlFlow[Int, String]) -> Int: -1,
    )
    assert_equal(matched_pair, 20)

    var p_lit = PlainExpr(PlainLit(5))
    var p_move = PlainExpr(PlainMove(Indirect(PlainExpr(PlainLit(5))), ProtoMovePayload(11)))
    assert_equal(sum_tag(p_lit), 0)
    assert_equal(sum_tag(p_move), 4)

    # Non-Layer[R], move-only inline PlainExpr works directly in fp.match (borrowing move-only payload!).
    var r1 = fp.match(
        p_move,
        lambda (l: PlainLit) -> Int: l.value,
        lambda (m: PlainMove) -> Int: m.payload.tag * 2,
        lambda (other: PlainExpr) -> Int: -1,
    )
    assert_equal(r1, 22)

    # Multi-subject fp.match combining move-only PlainExpr and move-only Choice.
    var r2 = fp.match(
        (p_lit^, c_a^),
        lambda (l: PlainLit, a: ProtoChoiceA) -> Int: l.value + a.x,
        lambda (other: PlainExpr, rest: Choice[ProtoChoiceData]) -> Int: -1,
    )
    assert_equal(r2, 47)


def test_raw_single_node_and_phantom_edge_cases() raises:
    # Shared root raw single-Node match (uses borrowed _run_inline fast path).
    var shared_lit: PNode = ProtoNLit(13)
    var alias = shared_lit
    assert_true(shared_lit.shared())
    var raw_out = fp.match(
        shared_lit,
        lambda (l: ProtoNLit) -> Int: l.value + 1,
        lambda (other: PNode) -> Int: 0,
    )
    assert_equal(raw_out, 14)
    assert_equal(alias.tag(), 0)

    # R == Node[F] must still fold children (folded-before-raw rule).
    var tree: PNode = ProtoNAdd(PNode(ProtoNLit(2)), PNode(ProtoNLit(3)))
    var rebuilt = fp.match(
        tree,
        lambda (l: ProtoNLit) -> PNode: ProtoNLit(l.value * 10),
        lambda (a: ProtoNAdd[PNode]) -> PNode: ProtoNLit(
            a.left[ProtoNLit].value + a.right[ProtoNLit].value
        ),
        lambda (n: PNode) -> PNode: n,
    )
    assert_equal(rebuilt[ProtoNLit].value, 50)

    # Phantom parameterized constructor (`PhantomBox[Int]` vs stored `PhantomBox[Node[PhantomData]]`).
    var ph: Node[PhantomData] = PhantomBox[Node[PhantomData]](99)
    var ph_res = fp.match(
        ph,
        lambda (b: PhantomBox[Int]) -> Int: b.x + 1,
    )
    assert_equal(ph_res, 100)


@fieldwise_init
struct TriLit(Copyable):
    var value: Int


@fieldwise_init
struct TriBranch[R: Value](Movable):
    var a: Self.R
    var b: Self.R
    var c: Self.R
    var bias: Int


struct TriData(Data):
    comptime Layer[R: Value] = Cases[TriLit, TriBranch[R]]


comptime TriNode = Node[TriData]


struct TriFold(FoldHandler):
    comptime Result = Int

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[Self.Result, _]) -> Self.Result:
        comptime if C == TriLit:
            return rebind[TriLit](payload).value
        else:
            ref br = rebind[TriBranch[TriNode]](payload)
            return children[0] + children[1] * 2 + children[2] * 3 + br.bias


def test_may_share_memo_table_and_ternary_fast_path() raises:
    # 1. Strict tree vs external root alias vs internal sharing (direct and copy-after-build).
    var strict: PNode = ProtoNAdd(PNode(ProtoNLit(2)), PNode(ProtoNLit(3)))
    assert_false(strict._may_share())
    var ext_alias = strict
    assert_true(strict.shared())
    assert_false(strict._may_share())  # Aliasing root does not create internal sharing.
    assert_equal(ext_alias.tag(), 1)

    var leaf: PNode = ProtoNLit(5)
    var direct_dag: PNode = ProtoNAdd(leaf, leaf)
    assert_true(direct_dag._may_share())

    # Indirect copy-after-build sharing must still set _may_share on the LCA.
    var c1: PNode = ProtoNOpt(Optional(PNode(ProtoNLit(7))))
    assert_false(c1._may_share())
    var d2 = c1[ProtoNOpt[PNode]].item.value()
    var c2: PNode = ProtoNOpt(Optional(d2^))
    assert_true(c2._may_share())
    var indirect_dag: PNode = ProtoNAdd(c1^, c2^)
    assert_true(indirect_dag._may_share())

    # 2. _MemoTable resize (> 64 unique shared nodes) with heap-owning String results + raising unwind!
    var chain: List[TriNode] = List[TriNode]()
    chain.append(TriNode(TriLit(1)))
    for i in range(1, 200):
        var prev = chain[i - 1]
        var next_n: TriNode = TriBranch(prev, prev, TriNode(TriLit(i)), 1)
        chain.append(next_n)
    var big_tri = chain[len(chain) - 1]
    assert_true(big_tri._may_share())
    # Verify fp.match fast path (arity=3, memoized, String result forcing _MemoTable growth & destruction).
    var big_str = fp.match(
        big_tri,
        lambda (l: TriLit) -> String: String("v", l.value),
        lambda (b: TriBranch[String]) -> String: String(b.a.byte_length() + b.b.byte_length() + b.c.byte_length() + b.bias),
    )
    assert_true(big_str.byte_length() > 0)

    # Verify raising unwind with > 100 initialized String entries in _MemoTable (ASAN leak check).
    var caught = 0
    try:
        _ = fp.match(
            big_tri,
            lambda (l: TriLit) raises EvalError -> String: _tri_raise_on(l.value, 150),
            lambda (b: TriBranch[String]) -> String: String(b.a.byte_length() + b.b.byte_length() + b.c.byte_length()),
        )
    except e:
        caught = e.code
    assert_equal(caught, 150)

    # 3. Ternary (arity == 3) fixed-arity fast path with BOTH leaf and non-leaf 3rd child, in fp.match & bottom_up_fold!
    var tri_leaf_c: TriNode = TriBranch(
        TriNode(TriLit(1)),
        TriNode(TriBranch(TriNode(TriLit(2)), TriNode(TriLit(3)), TriNode(TriLit(4)), 10)),
        TriNode(TriLit(5)),
        100,
    )
    var tri_branch_c: TriNode = TriBranch(
        TriNode(TriLit(1)),
        TriNode(TriLit(2)),
        TriNode(TriBranch(TriNode(TriLit(3)), TriNode(TriLit(4)), TriNode(TriLit(5)), 10)),
        100,
    )
    # 1 + (2 + 3*2 + 4*3 + 10)*2 + 5*3 + 100 = 1 + 60 + 15 + 100 = 176
    # 1 + 2*2 + (3 + 4*2 + 5*3 + 10)*3 + 100 = 1 + 4 + 108 + 100 = 213
    assert_equal(
        fp.match(
            tri_leaf_c,
            lambda (l: TriLit) -> Int: l.value,
            lambda (b: TriBranch[Int]) -> Int: b.a + b.b * 2 + b.c * 3 + b.bias,
        ),
        176,
    )
    assert_equal(
        fp.match(
            tri_branch_c,
            lambda (l: TriLit) -> Int: l.value,
            lambda (b: TriBranch[Int]) -> Int: b.a + b.b * 2 + b.c * 3 + b.bias,
        ),
        213,
    )
    assert_equal(bottom_up_fold(tri_leaf_c, TriFold()), 176)
    assert_equal(bottom_up_fold(tri_branch_c, TriFold()), 213)

    # 4. Next(target) jumping from a strict tree root (_may_share == False) into a 2^30 DAG via context!
    var exp_dag: TriNode = TriLit(1)
    for _ in range(30):
        exp_dag = TriBranch(exp_dag, exp_dag, TriNode(TriLit(0)), 0)
    assert_true(exp_dag._may_share())
    # Wrap strict root with height > exp_dag._height() (32 > 31) so Next(exp_dag) is strictly smaller!
    var tall_strict: TriNode = TriLit(0)
    for _ in range(32):
        tall_strict = TriBranch(tall_strict^, TriNode(TriLit(0)), TriNode(TriLit(0)), 0)
    assert_false(tall_strict._may_share())
    var via_next = fp.match(
        tall_strict,
        lambda (l: TriLit, ctx: TriNode) -> Int: l.value,
        fp.when[
            lambda (b: TriBranch[TriNode], ctx: TriNode) -> Bool: b.a.tag() == 1 and b.c.tag() == 0 and b.bias == 0 and b.a._height() >= ctx._height(),
            lambda (b: TriBranch[TriNode], ctx: TriNode) -> Next[TriNode]: Next(ctx),
        ],
        lambda (b: TriBranch[Int], ctx: TriNode) -> Int: b.a + b.b + b.c,
        context=exp_dag,
    )
    assert_equal(via_next, 1 << 30)


def _tri_raise_on(v: Int, target: Int) raises EvalError -> String:
    if v == target:
        raise EvalError(v)
    return String("ok-", v)


def test_deep_flat_fold_stack_safety() raises:
    var cur_n: PNode = ProtoNLit(1)
    var cur_p = Indirect(PlainExpr(PlainLit(1)))
    var cur_o = Owned(OwnedExpr(OwnedLit(1)))
    for _ in range(50_000):
        cur_n = ProtoNOpt(Optional(cur_n))
        cur_p = Indirect(PlainExpr(PlainOpt(Optional(cur_p))))
        cur_o = Owned(OwnedExpr(OwnedMove(cur_o^, ProtoMovePayload(1))))
    assert_equal(bottom_up_fold(cur_n, ProtoIntEval()), 1)
    assert_equal(bottom_up_fold(cur_p.deref(), ProtoIntEval()), 1)
    assert_equal(bottom_up_fold(cur_o.deref(), ProtoIntEval()), 50_001)


# ----------------------------------------------------------------- soundness regressions


@fieldwise_init
struct ZeroIdHandle[T: Value](ChildHandle, Identifiable, ImplicitlyCopyable, Movable):
    """Arena-style handle whose valid node indices start at `0`."""

    comptime Target = Self.T
    var pool: Pointer[Self.T, ImmUntrackedOrigin]
    var index: Int
    var is_shared: Bool

    def deref[o: ImmOrigin, //](ref[o] self) -> ref[o] Self.Target:
        return self.pool.unsafe_offset(self.index).unsafe_origin_cast[o]()[]

    def identity(self) -> Int:
        return self.index

    def shared(self) -> Bool:
        return self.is_shared


@fieldwise_init
struct ArenaLit(Movable):
    var value: Int


@fieldwise_init
struct ArenaAdd(Movable):
    var left: ZeroIdHandle[ArenaFixedExpr]
    var right: ZeroIdHandle[ArenaFixedExpr]


struct ArenaFixedExpr(InductiveUnion, Movable):
    comptime Cases = Cases[ArenaLit, ArenaAdd]
    comptime Child = ZeroIdHandle[Self]
    var _value: Self.Cases.Subject

    def __init__(out self, var value: ArenaLit):
        self._value = Self.Cases.make[0](value^)

    def __init__(out self, var value: ArenaAdd):
        self._value = Self.Cases.make[1](value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


@fieldwise_init
struct ArenaLSeq(Movable):
    var items: List[ZeroIdHandle[ArenaListExpr]]


struct ArenaListExpr(InductiveUnion, Movable):
    comptime Cases = Cases[ArenaLit, ArenaLSeq]
    comptime Child = ZeroIdHandle[Self]
    var _value: Self.Cases.Subject

    def __init__(out self, var value: ArenaLit):
        self._value = Self.Cases.make[0](value^)

    def __init__(out self, var value: ArenaLSeq):
        self._value = Self.Cases.make[1](value^)

    def tag(self) -> Int:
        return Self.Cases.tag(self._value)

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.project[i](self)


struct ArenaCountEval(FoldHandler, Movable):
    comptime Result = Int
    var calls: Int

    def __init__(out self):
        self.calls = 0

    def fold[C: Value](mut self, ref payload: C, children: Span[Self.Result, _]) -> Int:
        self.calls += 1
        comptime if C == ArenaLit:
            return rebind[ArenaLit](payload).value
        var total = 0
        for c in children:
            total += c
        return total


@fieldwise_init
struct AbaLeaf(Copyable, Movable):
    var v: Int


@fieldwise_init
struct AbaDup[R: Value](Movable):
    var a: Self.R
    var b: Self.R


@fieldwise_init
struct AbaStep[R: Value](Movable):
    var tag: Int
    var dummy: Self.R


struct AbaData(Data):
    comptime Layer[R: Value] = Cases[AbaLeaf, AbaDup[R], AbaStep[R]]


comptime AbaNode = Node[AbaData]


def _aba_leaf(x: AbaLeaf) -> Int:
    return x.v


def _aba_dup(x: AbaDup[Int]) -> Int:
    return x.a + x.b


def _aba_step(x: AbaStep[AbaNode]) -> Next[AbaNode]:
    var sub = AbaNode(AbaLeaf(x.tag))
    return Next(AbaNode(AbaDup(sub, sub)))


def test_soundness_regressions() raises:
    # 1. _MemoTable supports key == 0 safely (no uninit read, no leak on overwrite/grow/deinit).
    var tbl = _MemoTable[String]()
    assert_false(Bool(tbl.get(0)))
    tbl.put(0, String("zero-initial-heap-string-payload"))
    var z1 = tbl.get(0)
    assert_true(Bool(z1))
    assert_equal(z1.take(), "zero-initial-heap-string-payload")
    tbl.put(0, String("zero-overwritten-heap-string-payload"))
    for k in range(1, 200):
        tbl.put(k, String("entry-", k))
    var z2 = tbl.get(0)
    assert_true(Bool(z2))
    assert_equal(z2.take(), "zero-overwritten-heap-string-payload")
    for k in range(1, 200):
        var v = tbl.get(k)
        assert_true(Bool(v))
        assert_equal(v.take(), String("entry-", k))

    # 2. Arena-style Identifiable with valid identity() == 0 memoizes on fixed-arity and general folds.
    var fixed_pool = List[ArenaFixedExpr](capacity=25)
    fixed_pool.append(ArenaFixedExpr(ArenaLit(7)))  # index 0!
    var base_ptr = fixed_pool.unsafe_ptr().as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
    for i in range(1, 21):
        var h = ZeroIdHandle[ArenaFixedExpr](base_ptr, i - 1, True)
        fixed_pool.append(ArenaFixedExpr(ArenaAdd(h, h)))
    var ev_fixed = ArenaCountEval()
    var fixed_sum = bottom_up_fold_memoized_mut(fixed_pool[20], ev_fixed)
    assert_equal(fixed_sum, 7 * (1 << 20))
    assert_equal(ev_fixed.calls, 21)

    var list_pool = List[ArenaListExpr](capacity=25)
    list_pool.append(ArenaListExpr(ArenaLit(5)))  # index 0!
    var lbase_ptr = list_pool.unsafe_ptr().as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
    for i in range(1, 21):
        var h = ZeroIdHandle[ArenaListExpr](lbase_ptr, i - 1, True)
        var items = List[ZeroIdHandle[ArenaListExpr]]()
        items.append(h)
        items.append(h)
        list_pool.append(ArenaListExpr(ArenaLSeq(items^)))
    var ev_list = ArenaCountEval()
    var list_sum = bottom_up_fold_memoized_mut(list_pool[20], ev_list)
    assert_equal(list_sum, 5 * (1 << 20))
    assert_equal(ev_list.calls, 21)

    # 3. fp.match with Next creating ephemeral shared subtrees must not suffer ABA memo corruption.
    var tall = AbaNode(AbaDup(AbaNode(AbaLeaf(0)), AbaNode(AbaLeaf(0))))
    var pair_root = AbaNode(AbaDup(AbaNode(AbaStep(10, tall)), AbaNode(AbaStep(20, tall))))
    assert_equal(fp.match(pair_root, _aba_leaf, _aba_dup, _aba_step), 60)

    var chain_root = AbaNode(AbaStep(0, tall))
    var expected = 0
    for k in range(1, 200):
        chain_root = AbaNode(AbaDup(chain_root^, AbaNode(AbaStep(k, tall))))
        expected += 2 * k
    assert_equal(fp.match(chain_root, _aba_leaf, _aba_dup, _aba_step), expected)


def main() raises:
    test_static_conformance()
    test_three_representations()
    test_stateful_and_memoized_dag_fold()
    test_typed_errors_and_unwind()
    test_indirect_and_owned_iterative_destruction()
    test_structural_eq()
    test_sum_view_and_inline_match()
    test_raw_single_node_and_phantom_edge_cases()
    test_may_share_memo_table_and_ternary_fast_path()
    test_deep_flat_fold_stack_safety()
    test_soundness_regressions()
