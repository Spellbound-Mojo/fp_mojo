"""Generic Tier 1 inductive algorithms over any `InductiveUnion`.

These algorithms depend only on `fp.adt.protocols`, `fp.adt.graph.GraphScratch`,
and private traversal/memo helpers: they have no knowledge of `Node`, `OwnedNode`,
`Choice`, `Indirect`, or `Owned`. Traversal borrows nodes directly through
`ChildHandle.deref` without copying handles or touching reference counts, using
inline small-buffer stacks (`_SmallStack`, zero heap allocation for depth <= 64)
and typed error propagation.
"""
from std.builtin.rebind import downcast, rebind_var
from std.os import abort
from fp.adt.protocols import CaseList, Identifiable, InductiveUnion, Value, _StrictTreeHint
from fp.adt._memo import _GenMemoTable, _LazyGenMemo, _LazyMemo, _MemoWord, _NoMemo
from fp.adt.reclaim import (
    _FIELD,
    _FIXED,
    _MANY,
    _MAYBE,
    _ONE,
    _admit_inductive,
    _array_len,
    _has_case_children,
    _is_std_opaque,
    _shape_of,
)
from fp.adt._fields import _FoldFields
from fp.adt._stack import _SMALL_STACK_DEFAULT, _SmallStack, _small_inline_cap
from fp.adt.graph import GraphScratch


trait BorrowVisitor:
    """Receives each active constructor of an `InductiveUnion` by immutable borrow.

    Implement `visit` generically over constructor structs `C: Value` and
    branch on `C` at compile time (`comptime if C == ...`), or inspect fields
    reflectively. Payloads are never copied, so move-only fields are supported.
    Override `should_descend` to prune subtrees without visiting their children,
    and `should_stop` to halt traversal immediately after a visit. `Error`
    defaults to `Never` for non-raising visitors; set `comptime Error` to
    propagate a typed error and short-circuit traversal on the first raise.
    """

    comptime Error: Value = Never
    """The error type raised by `visit` and `should_descend`; `Never` for a non-raising visitor."""

    def visit[C: Value](mut self, ref payload: C) raises Self.Error:
        """Inspect one active constructor by immutable borrow.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: An immutable reference to the active constructor.

        Raises:
            `Error` on failure, stopping traversal immediately.
        """
        ...

    @always_inline
    def should_descend[C: Value](mut self, ref payload: C) raises Self.Error -> Bool:
        """Decide whether to descend into the structural children of `payload`.

        Called immediately after `visit(payload)` on constructors that have
        structural child fields (unless `should_stop()` returned `True`). The
        default returns `True` and optimizes away when not overridden.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: An immutable reference to the active constructor.

        Returns:
            True to visit structural children, False to prune this subtree.

        Raises:
            `Error` on failure, stopping traversal immediately.
        """
        return True

    @always_inline
    def should_stop(self) -> Bool:
        """Return True to halt the entire traversal immediately after `visit` returns.

        Defaults to False; override for search predicates that stop as soon as a
        match or counterexample is found.

        Returns:
            True to stop traversal immediately, False to continue.
        """
        return False


trait FoldHandler:
    """Combines a borrowed constructor payload with its already-folded child results.

    Child results arrive in declaration-order traversal of `Child`,
    `List[Child]`, `Optional[Child]`, and `Array[Child, N]` fields as a
    borrowed `Span`. Payloads are never copied, so move-only fields are
    supported. `fold` takes `mut self` so stateful algebras need no interior
    mutability, and `Error` defaults to `Never` for non-raising folds. Override
    `enter` to prune or short-circuit subtrees before descending into their
    children.
    """

    comptime Result: Value
    """The folded result type produced for every node."""
    comptime Error: Value = Never
    """The error type raised by `enter` and `fold`; `Never` for a non-raising fold."""

    @always_inline
    def enter[C: Value](mut self, ref payload: C) raises Self.Error -> Optional[Self.Result]:
        """Optional pre-order hook called before descending into a constructor's children.

        Return `Optional(result)` to short-circuit this subtree without
        descending into its children or calling `fold`, or `None` (the default)
        to descend normally. When not overridden, the default `None` return
        inlines and optimizes away.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: An immutable reference to the active constructor.

        Returns:
            An immediate result to prune this subtree, or `None` to descend.

        Raises:
            `Error` on failure, unwinding pending frames and partial results.
        """
        return None

    def fold[C: Value](mut self, ref payload: C, children: Span[Self.Result, _]) raises Self.Error -> Self.Result:
        """Compute a node's result from its borrowed constructor and child results.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: An immutable reference to the active constructor.
            children: The folded results of this constructor's structural children, in order.

        Returns:
            The folded result for this node.

        Raises:
            `Error` on failure, unwinding pending frames and partial results.
        """
        ...


trait StatefulFoldHandler:
    """Bottom-up fold algebra over an `InductiveUnion` with top-down propagated state.

    Parallel to `GraphFoldHandler`, `StatefulFoldHandler` propagates top-down
    `State` (such as binder depth, scope environment, or contextual flags) into
    each structural child via `child_state`, supports pre-order pruning via
    `enter`, and memoizes shared DAGs by the 2-word composite key
    `(state_key(state), node_identity)` when run with `stateful_fold_memoized*`.
    """

    comptime Result: Value
    """The folded result type produced for every node."""
    comptime State: Copyable & Deinitable
    """Top-down state propagated from parents to children."""
    comptime Error: Value = Never
    """The error type raised by `enter`, `child_state`, and `fold`; `Never` when infallible."""

    @always_inline
    def state_key(self, state: Self.State) -> UInt64:
        """Return a `UInt64` memo-key component for `state`.

        Combined with each shared child's `identity()` into a 2-word exact memo
        key `(state_key(state), UInt64(identity))`. Defaults to `0`.

        Args:
            state: The current top-down state.

        Returns:
            A `UInt64` identifying `state` for memoization.
        """
        return UInt64(0)

    @always_inline
    def enter[C: Value](
        mut self, ref payload: C, state: Self.State
    ) raises Self.Error -> Optional[Self.Result]:
        """Optional pre-order hook called before descending into a constructor's children.

        Return `Optional(result)` to prune this subtree immediately without
        descending into children or calling `fold`, or `None` to descend.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: An immutable reference to the active constructor.
            state: The top-down state at this node.

        Returns:
            An immediate result to prune this subtree, or `None` to descend.

        Raises:
            `Error` on failure.
        """
        return None

    @always_inline
    def child_state[C: Value](
        self, ref payload: C, state: Self.State, index: Int
    ) raises Self.Error -> Self.State:
        """Compute the top-down state passed to the `index`-th structural child of `payload`.

        Defaults to forwarding `state` unchanged.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: An immutable reference to the parent constructor.
            state: The parent's top-down state.
            index: Zero-based structural child index in declaration order.

        Returns:
            The state for descending into that child.

        Raises:
            `Error` on failure.
        """
        return state.copy()

    def fold[C: Value](
        mut self, ref payload: C, state: Self.State, children: Span[Self.Result, _]
    ) raises Self.Error -> Self.Result:
        """Combine `payload`, its `state`, and its already-folded `children` into a result.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: An immutable reference to the active constructor.
            state: The top-down state at this node.
            children: Borrowed `Span` of folded child results in declaration order.

        Returns:
            The folded result for this node.

        Raises:
            `Error` on failure.
        """
        ...


# ----------------------------------------------------------------- shared memo backend adapters

comptime _MemoFlag[memoize: Bool]: Value = Bool if memoize else _NoMemo


trait _MemoStore(Movable):
    """Single-key memo interface shared by `_LazyMemo` and `GraphScratch`-backed walks."""

    comptime Val: Value

    def lookup(self, key: Int) -> Optional[Self.Val]:
        ...

    def store(mut self, key: Int, ref value: Self.Val):
        ...


struct _LocalMemo[R: Value, Memo: Copyable & Deinitable, memoize: Bool](_MemoStore):
    """Single-call lazy pointer-keyed memo table (0 bytes when `memoize == False`)."""

    comptime Val = Self.R
    var _inner: _LazyMemo[Self.R, Self.Memo, Self.memoize]

    @always_inline
    def __init__(out self):
        self._inner = _LazyMemo[Self.R, Self.Memo, Self.memoize]()

    @always_inline
    def lookup(self, key: Int) -> Optional[Self.R]:
        return self._inner.lookup(key)

    @always_inline
    def store(mut self, key: Int, ref value: Self.R):
        self._inner.store(key, value)


struct _ScratchMemo[R: Value, Memo: Copyable & Deinitable](_MemoStore):
    """Borrowed `GraphScratch` adapter using key `(0, UInt64(key))` in `_GenMemoTable`."""

    comptime Val = Self.R
    var _table: Pointer[_GenMemoTable[Self.Memo], MutUntrackedOrigin]

    @always_inline
    def __init__(out self, mut scratch: GraphScratch[Self.Memo]):
        self._table = Pointer(to=scratch._memo).unsafe_origin_cast[MutUntrackedOrigin]()

    @always_inline
    def lookup(self, key: Int) -> Optional[Self.R]:
        var found = self._table[].get(UInt64(0), UInt64(key))
        if found:
            return Optional(rebind_var[Self.R](found.take()))
        return None

    @always_inline
    def store(mut self, key: Int, ref value: Self.R):
        self._table[].put(UInt64(0), UInt64(key), rebind[Self.Memo](value).copy())


trait _GenMemoStore(Movable):
    """2-word `(state_key, node_key)` memo interface for `stateful_fold_memoized*`."""

    comptime Val: Value

    def get(self, a: UInt64, b: UInt64) -> Optional[Self.Val]:
        ...

    def put(mut self, a: UInt64, b: UInt64, ref value: Self.Val):
        ...


struct _LocalGenMemo[R: Value, Memo: Copyable & Deinitable, memoize: Bool](_GenMemoStore):
    comptime Val = Self.R
    var _inner: _LazyGenMemo[Self.Memo, Self.memoize]

    @always_inline
    def __init__(out self):
        self._inner = _LazyGenMemo[Self.Memo, Self.memoize]()

    @always_inline
    def get(self, a: UInt64, b: UInt64) -> Optional[Self.R]:
        comptime if Self.memoize:
            var found = self._inner.get(a, b)
            if found:
                return Optional(rebind_var[Self.R](found.take()))
        return None

    @always_inline
    def put(mut self, a: UInt64, b: UInt64, ref value: Self.R):
        comptime if Self.memoize:
            self._inner.put(a, b, rebind[Self.Memo](value).copy())


struct _ScratchGenMemo[R: Value, Memo: Copyable & Deinitable](_GenMemoStore):
    comptime Val = Self.R
    var _table: Pointer[_GenMemoTable[Self.Memo], MutUntrackedOrigin]

    @always_inline
    def __init__(out self, mut scratch: GraphScratch[Self.Memo]):
        self._table = Pointer(to=scratch._memo).unsafe_origin_cast[MutUntrackedOrigin]()

    @always_inline
    def get(self, a: UInt64, b: UInt64) -> Optional[Self.R]:
        var found = self._table[].get(a, b)
        if found:
            return Optional(rebind_var[Self.R](found.take()))
        return None

    @always_inline
    def put(mut self, a: UInt64, b: UInt64, ref value: Self.R):
        self._table[].put(a, b, rebind[Self.Memo](value).copy())


# ----------------------------------------------------------------- borrowed flat traversal

@always_inline
def _deref_ptr[S: InductiveUnion](ref child: S.Child) -> Pointer[S, ImmUntrackedOrigin]:
    """Borrow the target `S` behind `child` without copying handles or updating refcounts."""
    return Pointer(to=rebind[S](child.deref())).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()


@always_inline
def _is_strict_tree[S: InductiveUnion](root: S) -> Bool:
    """Whether `root` proves at O(1) cost that no internal sharing exists."""
    comptime if conforms_to(S, _StrictTreeHint):
        return not rebind[downcast[S, _StrictTreeHint]](root)._may_share()
    return False


@always_inline
def _root_key[S: InductiveUnion, memoize: Bool, only_shared: Bool](
    root: S, mut out_has_key: Bool, mut out_key: Int
):
    comptime if memoize and not only_shared and conforms_to(S, Identifiable):
        ref ident = rebind[downcast[S, Identifiable]](root)
        out_has_key = True
        out_key = ident.identity()
    else:
        out_has_key = False
        out_key = 0


@always_inline
def _record_child[S: InductiveUnion, memoize: Bool, only_shared: Bool = True](
    ref child: S.Child,
    mut out_node: Pointer[S, ImmUntrackedOrigin],
    mut out_has_key: Bool,
    mut out_key: Int,
):
    out_node = _deref_ptr[S](child)
    comptime if memoize:
        ref ident = rebind[downcast[S.Child, Identifiable]](child)
        comptime if only_shared:
            out_has_key = ident.shared()
            out_key = ident.identity() if out_has_key else 0
        else:
            out_has_key = True
            out_key = ident.identity()
    else:
        out_has_key = False
        out_key = 0


struct _VisitItem[S: InductiveUnion, memoize: Bool](Movable):
    """Pending visit entry: 8 bytes unmemoized, 24 bytes memoized."""

    var node: Pointer[Self.S, ImmUntrackedOrigin]
    var has_memo: _MemoFlag[Self.memoize]
    var memo_key: _MemoWord[Self.memoize]

    @always_inline
    def __init__(out self, node: Pointer[Self.S, ImmUntrackedOrigin], has_memo: Bool, memo_key: Int):
        self.node = node
        comptime if Self.memoize:
            self.has_memo = rebind_var[_MemoFlag[Self.memoize]](has_memo)
            self.memo_key = rebind_var[_MemoWord[Self.memoize]](memo_key)
        else:
            self.has_memo = rebind_var[_MemoFlag[Self.memoize]](_NoMemo())
            self.memo_key = rebind_var[_MemoWord[Self.memoize]](_NoMemo())


@always_inline
def _push_visit_child[S: InductiveUnion, memoize: Bool, only_shared: Bool, cap: Int](
    ref child: S.Child, mut pending: _SmallStack[_VisitItem[S, memoize], cap]
):
    var node = _deref_ptr[S](child)
    var has_key = False
    var key = 0
    _record_child[S, memoize, only_shared](child, node, has_key, key)
    pending.push(_VisitItem[S, memoize](node, has_key, key))


@always_inline
def _push_children_slot[S: InductiveUnion, T: AnyType, memoize: Bool, only_shared: Bool, cap: Int](
    ref slot: T, mut pending: _SmallStack[_VisitItem[S, memoize], cap]
):
    comptime shape = _shape_of[S.Child, T]()
    comptime if shape == _ONE:
        _push_visit_child[S, memoize, only_shared](rebind[S.Child](slot), pending)
    elif shape == _MANY:
        ref items = rebind[List[S.Child]](slot)
        var idx = len(items)
        while idx > 0:
            idx -= 1
            _push_visit_child[S, memoize, only_shared](items.unsafe_get(idx), pending)
    elif shape == _MAYBE:
        ref maybe = rebind[Optional[S.Child]](slot)
        if maybe:
            _push_visit_child[S, memoize, only_shared](maybe.unsafe_value(), pending)
    elif shape == _FIXED:
        comptime N = _array_len[S.Child, T]()
        ref fixed = rebind[Array[S.Child, N]](slot)
        var idx = N
        while idx > 0:
            idx -= 1
            _push_visit_child[S, memoize, only_shared](fixed[idx], pending)


@always_inline
def _push_children_reversed[S: InductiveUnion, C: AnyType, memoize: Bool, only_shared: Bool, cap: Int](
    ref payload: C, mut pending: _SmallStack[_VisitItem[S, memoize], cap]
):
    """Push borrowed pointers to structural children in reverse order for left-to-right DFS."""
    comptime if _shape_of[S.Child, C]() != _FIELD:
        _push_children_slot[S, C, memoize, only_shared](payload, pending)
        return
    comptime if reflect[C].is_struct() and not _is_std_opaque[C]():
        comptime fields = reflect[C].field_types()
        comptime count = reflect[C].field_count()
        comptime for fr in range(count):
            comptime f = count - 1 - fr
            _push_children_slot[S, fields[f], memoize, only_shared](reflect[C].field_ref[f](payload), pending)


def _borrowed_visit_impl[S: InductiveUnion, V: BorrowVisitor, M: _MemoStore, memoize: Bool, only_shared: Bool](
    root: S, mut visitor: V, mut seen: M
) raises downcast[V, BorrowVisitor].Error where M.Val == UInt8:
    var pending = _SmallStack[_VisitItem[S, memoize], _SMALL_STACK_DEFAULT]()
    var r_has = False
    var r_key = 0
    _root_key[S, memoize, only_shared](root, r_has, r_key)
    pending.push(
        _VisitItem[S, memoize](
            Pointer(to=root).as_imm().unsafe_origin_cast[ImmUntrackedOrigin](), r_has, r_key
        )
    )
    while pending:
        var item = pending.pop()
        comptime if memoize:
            if rebind[Bool](item.has_memo):
                if seen.lookup(rebind[Int](item.memo_key)):
                    continue
        var tag = item.node[].tag()
        var matched = False
        comptime for i in range(S.Cases.count):
            if tag == i:
                matched = True
                ref payload = item.node[].get[i]()
                visitor.visit(payload)
                comptime if memoize:
                    if rebind[Bool](item.has_memo):
                        var marker = UInt8(1)
                        seen.store(rebind[Int](item.memo_key), rebind[M.Val](marker))
                if visitor.should_stop():
                    return
                comptime if _has_case_children[S.Child, S.Cases.Case[i]]():
                    if visitor.should_descend(payload):
                        _push_children_reversed[S, S.Cases.Case[i], memoize, only_shared](payload, pending)
                break
        if not matched:
            abort("InductiveUnion: invalid case tag")


def borrowed_visit[S: InductiveUnion, V: BorrowVisitor](
    root: S, mut visitor: V
) raises downcast[V, BorrowVisitor].Error:
    """Visit every node reachable from `root` in pre-order using constant native stack.

    Active constructors are passed to `visitor.visit` by immutable borrow without
    copying payloads or child handles, using an inline small-buffer stack (zero
    heap allocation for depth <= 64). Override `visitor.should_descend` to prune
    subtrees without visiting their children, or `visitor.should_stop` to halt
    immediately. If `visitor.visit` or `visitor.should_descend` raises, traversal
    stops immediately and propagates the error unchanged.

    Examples:
        ```mojo
        var leaves = Leaves(0)
        borrowed_visit(tree, leaves)
        assert_equal(leaves.count, 2)
        ```

    See also:
        `docs/examples/graph_traversal.mojo`

    Parameters:
        S: The `InductiveUnion` value type (`S.Child.Target` must equal `S`).
        V: The `BorrowVisitor` implementation.

    Args:
        root: The root value to visit, borrowed.
        visitor: The visitor receiving each active constructor in pre-order.

    Raises:
        `V.Error` if `visitor.visit` or `visitor.should_descend` raises; nothing when `V.Error` is `Never`.
    """
    comptime admitted = _admit_inductive[S, "borrowed_visit"]()
    comptime if admitted:
        var seen = _LocalMemo[UInt8, UInt8, False]()
        _borrowed_visit_impl[S, V, _LocalMemo[UInt8, UInt8, False], False, True](root, visitor, seen)


def borrowed_visit_memoized[S: InductiveUnion, V: BorrowVisitor](
    root: S, mut visitor: V
) raises downcast[V, BorrowVisitor].Error:
    """Visit every distinct node reachable from a shared `InductiveUnion` DAG in pre-order.

    Shared `S.Child` handles (`shared()` is true) are recorded under
    `identity()` so each shared sub-DAG is visited at most once per invocation.
    Strict-tree `Node` values automatically elide the memo table. Uses the same
    borrowed inline-stack loop, `should_stop`, and `should_descend` pruning as
    `borrowed_visit`. Requires `S.Child` to conform to `Identifiable`.

    Parameters:
        S: An `InductiveUnion` whose `Child` conforms to `Identifiable` and targets `S`.
        V: The `BorrowVisitor` implementation.

    Args:
        root: The root value to visit, borrowed.
        visitor: The visitor receiving each distinct active constructor in pre-order.

    Raises:
        `V.Error` if `visitor.visit` or `visitor.should_descend` raises; nothing when `V.Error` is `Never`.
    """
    comptime admitted = _admit_inductive[S, "borrowed_visit_memoized"]()
    comptime ident_ok = conforms_to(S.Child, Identifiable)
    comptime assert ident_ok, "borrowed_visit_memoized: InductiveUnion.Child must conform to Identifiable"
    comptime if admitted and ident_ok:
        if _is_strict_tree(root):
            var no_seen = _LocalMemo[UInt8, UInt8, False]()
            _borrowed_visit_impl[S, V, _LocalMemo[UInt8, UInt8, False], False, True](root, visitor, no_seen)
            return
        var seen = _LocalMemo[UInt8, UInt8, True]()
        _borrowed_visit_impl[S, V, _LocalMemo[UInt8, UInt8, True], True, True](root, visitor, seen)


def borrowed_visit_memoized[S: InductiveUnion, V: BorrowVisitor](
    root: S,
    mut visitor: V,
    mut scratch: GraphScratch[UInt8],
    keep_memo: Bool = False,
) raises downcast[V, BorrowVisitor].Error:
    """Visit every distinct node reachable from `root` using a reusable `GraphScratch[UInt8]`.

    Reuses `scratch` with O(1) generation clearing for zero heap allocation per
    call once warmed (depth <= 64). Pass `keep_memo=True` to retain visited
    entries across multiple roots in a shared forest.

    Parameters:
        S: An `InductiveUnion` whose `Child` conforms to `Identifiable` and targets `S`.
        V: The `BorrowVisitor` implementation.

    Args:
        root: The root value to visit, borrowed.
        visitor: The visitor receiving each distinct active constructor in pre-order.
        scratch: Reusable generation-stamped workspace.
        keep_memo: When True, retain entries already in `scratch` instead of clearing first.

    Raises:
        `V.Error` if `visitor.visit` or `visitor.should_descend` raises; nothing when `V.Error` is `Never`.
    """
    comptime admitted = _admit_inductive[S, "borrowed_visit_memoized"]()
    comptime ident_ok = conforms_to(S.Child, Identifiable)
    comptime assert ident_ok, "borrowed_visit_memoized: InductiveUnion.Child must conform to Identifiable"
    comptime if admitted and ident_ok:
        if not keep_memo:
            scratch.clear()
        var seen = _ScratchMemo[UInt8, UInt8](scratch)
        _borrowed_visit_impl[S, V, _ScratchMemo[UInt8, UInt8], True, False](root, visitor, seen)


# ----------------------------------------------------------------- compact fold frames

struct _StructuralFields[S: InductiveUnion](_FoldFields):
    comptime count = Self.S.Cases.count
    comptime Case[i: Int] = Self.S.Cases.Case[i]
    comptime Child = Self.S.Child

    @staticmethod
    def selected[i: Int, f: Int]() -> Bool:
        return _shape_of[Self.Child, reflect[Self.Case[i]].field_types()[f]]() != _FIELD


@always_inline
def _is_union_leaf_tag[S: InductiveUnion](tag: Int) -> Bool:
    if tag < 0 or tag >= S.Cases.count:
        abort("InductiveUnion: invalid case tag")
    return _StructuralFields[S].is_leaf(tag)


struct _FastFoldFrame[S: InductiveUnion, memoize: Bool](Movable):
    """Compact fixed-arity fold frame: 16 bytes unmemoized, 24 bytes memoized."""

    var node: Pointer[Self.S, ImmUntrackedOrigin]
    var ctor: UInt16
    var ord: UInt8
    var has_memo: _MemoFlag[Self.memoize]
    var memo_key: _MemoWord[Self.memoize]

    @always_inline
    def __init__(
        out self,
        node: Pointer[Self.S, ImmUntrackedOrigin],
        ctor: Int,
        ord: Int,
        has_memo: Bool,
        memo_key: Int,
    ):
        self.node = node
        self.ctor = UInt16(ctor)
        self.ord = UInt8(ord)
        comptime if Self.memoize:
            self.has_memo = rebind_var[_MemoFlag[Self.memoize]](has_memo)
            self.memo_key = rebind_var[_MemoWord[Self.memoize]](memo_key)
        else:
            self.has_memo = rebind_var[_MemoFlag[Self.memoize]](_NoMemo())
            self.memo_key = rebind_var[_MemoWord[Self.memoize]](_NoMemo())


@always_inline
def _fold_leaf_dispatch[S: InductiveUnion, H: FoldHandler, val_cap: Int](
    node: Pointer[S, ImmUntrackedOrigin],
    tag: Int,
    mut handler: H,
    results: _SmallStack[downcast[H, FoldHandler].Result, val_cap],
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    comptime for i in range(S.Cases.count):
        comptime if _StructuralFields[S].arity[i]() == 0:
            if tag == i:
                ref payload = node[].get[i]()
                var early = handler.enter(payload)
                if early:
                    return early.take()
                return handler.fold(payload, results.empty_span())
    abort("InductiveUnion: invalid leaf tag")


@always_inline
def _descend_fixed[
    S: InductiveUnion, H: FoldHandler, M: _MemoStore, memoize: Bool, only_shared: Bool, frame_cap: Int, val_cap: Int
](
    mut current: Pointer[S, ImmUntrackedOrigin],
    mut current_has_key: Bool,
    mut current_key: Int,
    mut frames: _SmallStack[_FastFoldFrame[S, memoize], frame_cap],
    results: _SmallStack[downcast[H, FoldHandler].Result, val_cap],
    mut memo: M,
    mut handler: H,
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result where M.Val == downcast[H, FoldHandler].Result:
    """Descend from `current` until a leaf, `enter` prune, or memo hit produces an `R` directly."""
    comptime R = downcast[H, FoldHandler].Result
    while True:
        comptime if memoize:
            if current_has_key:
                var cached = memo.lookup(current_key)
                if cached:
                    return rebind_var[R](cached.take())
        var ctor = current[].tag()
        var matched = False
        comptime for i in range(S.Cases.count):
            if ctor == i:
                matched = True
                ref payload = current[].get[i]()
                var early = handler.enter(payload)
                if early:
                    var res = early.take()
                    comptime if memoize:
                        if current_has_key:
                            memo.store(current_key, rebind[M.Val](res))
                    return res^
                comptime arity = _StructuralFields[S].arity[i]()
                comptime if arity == 0:
                    var res = handler.fold(payload, results.empty_span())
                    comptime if memoize:
                        if current_has_key:
                            memo.store(current_key, rebind[M.Val](res))
                    return res^
                else:
                    comptime f0 = _StructuralFields[S].field_at[i, 0]()
                    var next_node = current
                    var next_has_key = False
                    var next_key = 0
                    _record_child[S, memoize, only_shared](
                        rebind[S.Child](reflect[S.Cases.Case[i]].field_ref[f0](payload)),
                        next_node,
                        next_has_key,
                        next_key,
                    )
                    frames.push(_FastFoldFrame[S, memoize](current, ctor, 1, current_has_key, current_key))
                    current = next_node
                    current_has_key = next_has_key
                    current_key = next_key
                break
        if not matched:
            abort("InductiveUnion: invalid case tag")


@always_inline
def _fold_leaf_memoized[
    S: InductiveUnion, H: FoldHandler, M: _MemoStore, memoize: Bool, val_cap: Int
](
    node: Pointer[S, ImmUntrackedOrigin],
    tag: Int,
    has_key: Bool,
    key: Int,
    mut memo: M,
    mut handler: H,
    results: _SmallStack[downcast[H, FoldHandler].Result, val_cap],
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result where M.Val == downcast[H, FoldHandler].Result:
    comptime R = downcast[H, FoldHandler].Result
    comptime if memoize:
        if has_key:
            var cached = memo.lookup(key)
            if cached:
                return rebind_var[R](cached.take())
            var val = _fold_leaf_dispatch[S, H](node, tag, handler, results)
            memo.store(key, rebind[M.Val](val))
            return val^
    return _fold_leaf_dispatch[S, H](node, tag, handler, results)


@always_inline
def _complete_fixed_frame[
    S: InductiveUnion, R: Value, M: _MemoStore, memoize: Bool, frame_cap: Int
](
    mut frames: _SmallStack[_FastFoldFrame[S, memoize], frame_cap],
    mut memo: M,
    var res: R,
) -> Optional[R] where M.Val == R:
    comptime if memoize:
        ref top = frames.top()
        if rebind[Bool](top.has_memo):
            memo.store(rebind[Int](top.memo_key), rebind[M.Val](res))
    frames.drop()
    return Optional(res^)


@always_inline
def _resume_fixed_case[
    S: InductiveUnion, H: FoldHandler, M: _MemoStore, memoize: Bool, only_shared: Bool, i: Int, frame_cap: Int, val_cap: Int
](
    mut frames: _SmallStack[_FastFoldFrame[S, memoize], frame_cap],
    mut results: _SmallStack[downcast[H, FoldHandler].Result, val_cap],
    var acc: downcast[H, FoldHandler].Result,
    mut current: Pointer[S, ImmUntrackedOrigin],
    mut current_has_key: Bool,
    mut current_key: Int,
    mut memo: M,
    mut handler: H,
) raises downcast[H, FoldHandler].Error -> Optional[downcast[H, FoldHandler].Result] where M.Val == downcast[H, FoldHandler].Result:
    comptime R = downcast[H, FoldHandler].Result
    comptime arity = _StructuralFields[S].arity[i]()
    ref top = frames.top()
    ref payload = top.node[].get[i]()
    comptime if arity == 1:
        var one: Array[R, 1] = [acc^]
        var res = handler.fold(payload, Span(one))
        return _complete_fixed_frame[S, R, M, memoize](frames, memo, res^)
    elif arity == 2:
        if top.ord == 1:
            comptime f1 = _StructuralFields[S].field_at[i, 1]()
            var next_node = current
            var next_has_key = False
            var next_key = 0
            _record_child[S, memoize, only_shared](
                rebind[S.Child](reflect[S.Cases.Case[i]].field_ref[f1](payload)),
                next_node,
                next_has_key,
                next_key,
            )
            var next_tag = next_node[].tag()
            if _is_union_leaf_tag[S](next_tag):
                var r_val = _fold_leaf_memoized[S, H, M, memoize](
                    next_node, next_tag, next_has_key, next_key, memo, handler, results
                )
                var pair: Array[R, 2] = [acc^, r_val^]
                var res = handler.fold(payload, Span(pair))
                return _complete_fixed_frame[S, R, M, memoize](frames, memo, res^)
            results.push(acc^)
            top.ord = UInt8(2)
            current = next_node
            current_has_key = next_has_key
            current_key = next_key
            return None
        var l_val = results.pop()
        var pair: Array[R, 2] = [l_val^, acc^]
        var res = handler.fold(payload, Span(pair))
        return _complete_fixed_frame[S, R, M, memoize](frames, memo, res^)
    else:
        var next_ord = Int(top.ord)
        if next_ord < arity:
            var next_node = current
            var next_has_key = False
            var next_key = 0
            comptime for ord in range(1, arity):
                if next_ord == ord:
                    comptime fk = _StructuralFields[S].field_at[i, ord]()
                    _record_child[S, memoize, only_shared](
                        rebind[S.Child](reflect[S.Cases.Case[i]].field_ref[fk](payload)),
                        next_node,
                        next_has_key,
                        next_key,
                    )
            var next_tag = next_node[].tag()
            if next_ord == arity - 1 and _is_union_leaf_tag[S](next_tag):
                var r_val = _fold_leaf_memoized[S, H, M, memoize](
                    next_node, next_tag, next_has_key, next_key, memo, handler, results
                )
                var base = len(results) - (arity - 2)
                results.push(acc^)
                results.push(r_val^)
                var res = handler.fold(payload, results.span_from(base))
                results.shrink(base)
                return _complete_fixed_frame[S, R, M, memoize](frames, memo, res^)
            results.push(acc^)
            top.ord = UInt8(next_ord + 1)
            current = next_node
            current_has_key = next_has_key
            current_key = next_key
            return None
        var base = len(results) - (arity - 1)
        results.push(acc^)
        var res = handler.fold(payload, results.span_from(base))
        results.shrink(base)
        return _complete_fixed_frame[S, R, M, memoize](frames, memo, res^)


@always_inline
def _resume_fixed_step[
    S: InductiveUnion, H: FoldHandler, M: _MemoStore, memoize: Bool, only_shared: Bool, frame_cap: Int, val_cap: Int
](
    mut frames: _SmallStack[_FastFoldFrame[S, memoize], frame_cap],
    mut results: _SmallStack[downcast[H, FoldHandler].Result, val_cap],
    var acc: downcast[H, FoldHandler].Result,
    mut current: Pointer[S, ImmUntrackedOrigin],
    mut current_has_key: Bool,
    mut current_key: Int,
    mut memo: M,
    mut handler: H,
) raises downcast[H, FoldHandler].Error -> Optional[downcast[H, FoldHandler].Result] where M.Val == downcast[H, FoldHandler].Result:
    """Advance the top fixed-arity fold frame, eliding tag dispatch when only one constructor suspends."""
    comptime suspended = _StructuralFields[S].suspending()
    comptime if suspended[0] == 1:
        comptime only = suspended[1]
        return _resume_fixed_case[S, H, M, memoize, only_shared, only](
            frames, results, acc^, current, current_has_key, current_key, memo, handler
        )
    var ctor = Int(frames.top().ctor)
    comptime for i in range(S.Cases.count):
        comptime if _StructuralFields[S].arity[i]() > 0:
            if ctor == i:
                return _resume_fixed_case[S, H, M, memoize, only_shared, i](
                    frames, results, acc^, current, current_has_key, current_key, memo, handler
                )
    abort("InductiveUnion: invalid suspended frame tag")


def _bottom_up_fold_fixed[
    S: InductiveUnion, H: FoldHandler, M: _MemoStore, memoize: Bool, only_shared: Bool
](
    root: S, mut handler: H, mut memo: M
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result where M.Val == downcast[H, FoldHandler].Result:
    """16B/24B fixed-arity fold loop with inline `_SmallStack`, inline right-leaf path, and `acc` register."""
    comptime R = downcast[H, FoldHandler].Result
    comptime val_cap = _small_inline_cap[R, _SMALL_STACK_DEFAULT]()
    var frames = _SmallStack[_FastFoldFrame[S, memoize], _SMALL_STACK_DEFAULT]()
    var results = _SmallStack[R, val_cap]()
    var current = Pointer(to=root).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
    var current_has_key = False
    var current_key = 0
    _root_key[S, memoize, only_shared](root, current_has_key, current_key)
    while True:
        var acc = _descend_fixed[S, H, M, memoize, only_shared](
            current, current_has_key, current_key, frames, results, memo, handler
        )
        while True:
            if not frames:
                return acc^
            var done = _resume_fixed_step[S, H, M, memoize, only_shared](
                frames, results, acc^, current, current_has_key, current_key, memo, handler
            )
            if not done:
                break
            acc = done.take()


struct _FoldFrame[S: InductiveUnion, memoize: Bool](Movable):
    """Compact flat cursor frame: 24 bytes without memoization."""

    var node: Pointer[Self.S, ImmUntrackedOrigin]
    var base: Int
    var sub: UInt32
    var ctor: UInt16
    var field: UInt16
    var has_memo: _MemoFlag[Self.memoize]
    var memo_key: _MemoWord[Self.memoize]

    @always_inline
    def __init__(
        out self,
        node: Pointer[Self.S, ImmUntrackedOrigin],
        ctor: Int,
        field: Int,
        sub: Int,
        base: Int,
        has_memo: Bool,
        memo_key: Int,
    ):
        self.node = node
        self.base = base
        self.sub = UInt32(sub)
        self.ctor = UInt16(ctor)
        self.field = UInt16(field)
        comptime if Self.memoize:
            self.has_memo = rebind_var[_MemoFlag[Self.memoize]](has_memo)
            self.memo_key = rebind_var[_MemoWord[Self.memoize]](memo_key)
        else:
            self.has_memo = rebind_var[_MemoFlag[Self.memoize]](_NoMemo())
            self.memo_key = rebind_var[_MemoWord[Self.memoize]](_NoMemo())


@always_inline
def _next_child_slot[S: InductiveUnion, T: AnyType, f: Int, memoize: Bool, only_shared: Bool](
    ref slot: T,
    mut field: Int,
    mut sub: Int,
    mut out_node: Pointer[S, ImmUntrackedOrigin],
    mut out_has_key: Bool,
    mut out_key: Int,
) -> Bool:
    comptime shape = _shape_of[S.Child, T]()
    comptime if shape == _ONE:
        if field <= f:
            field = f + 1
            sub = 0
            _record_child[S, memoize, only_shared](rebind[S.Child](slot), out_node, out_has_key, out_key)
            return True
    elif shape == _MANY:
        if field <= f:
            ref items = rebind[List[S.Child]](slot)
            if field < f:
                field = f
                sub = 0
            if sub < len(items):
                _record_child[S, memoize, only_shared](items.unsafe_get(sub), out_node, out_has_key, out_key)
                sub += 1
                return True
            field = f + 1
            sub = 0
    elif shape == _MAYBE:
        if field <= f:
            field = f + 1
            sub = 0
            ref maybe = rebind[Optional[S.Child]](slot)
            if maybe:
                _record_child[S, memoize, only_shared](maybe.unsafe_value(), out_node, out_has_key, out_key)
                return True
    elif shape == _FIXED:
        if field <= f:
            comptime N = _array_len[S.Child, T]()
            ref fixed = rebind[Array[S.Child, N]](slot)
            if field < f:
                field = f
                sub = 0
            if sub < N:
                _record_child[S, memoize, only_shared](fixed[sub], out_node, out_has_key, out_key)
                sub += 1
                return True
            field = f + 1
            sub = 0
    return False


@always_inline
def _next_child_in_case[S: InductiveUnion, C: AnyType, memoize: Bool, only_shared: Bool](
    ref payload: C,
    mut field: Int,
    mut sub: Int,
    mut out_node: Pointer[S, ImmUntrackedOrigin],
    mut out_has_key: Bool,
    mut out_key: Int,
) -> Bool:
    """Advance `(field, sub)` to the next structural child of `payload`."""
    comptime if _shape_of[S.Child, C]() != _FIELD:
        return _next_child_slot[S, C, 0, memoize, only_shared](payload, field, sub, out_node, out_has_key, out_key)
    comptime if reflect[C].is_struct() and not _is_std_opaque[C]():
        comptime fields = reflect[C].field_types()
        comptime count = reflect[C].field_count()
        comptime for f in range(count):
            if _next_child_slot[S, fields[f], f, memoize, only_shared](
                reflect[C].field_ref[f](payload), field, sub, out_node, out_has_key, out_key
            ):
                return True
        field = count
        sub = 0
    return False


@always_inline
def _resume_step[S: InductiveUnion, H: FoldHandler, memoize: Bool, only_shared: Bool, val_cap: Int](
    mut top: _FoldFrame[S, memoize],
    mut handler: H,
    results: _SmallStack[downcast[H, FoldHandler].Result, val_cap],
    mut out_node: Pointer[S, ImmUntrackedOrigin],
    mut out_has_key: Bool,
    mut out_key: Int,
) raises downcast[H, FoldHandler].Error -> Optional[downcast[H, FoldHandler].Result]:
    """Resume a non-leaf ancestor frame in one dispatch: either advance to its next child or fold it."""
    var ctor = Int(top.ctor)
    var field = Int(top.field)
    var sub = Int(top.sub)
    comptime for i in range(S.Cases.count):
        comptime if _has_case_children[S.Child, S.Cases.Case[i]]():
            if ctor == i:
                ref payload = top.node[].get[i]()
                if _next_child_in_case[S, S.Cases.Case[i], memoize, only_shared](
                    payload, field, sub, out_node, out_has_key, out_key
                ):
                    top.field = UInt16(field)
                    top.sub = UInt32(sub)
                    return None
                return Optional(handler.fold(payload, results.span_from(top.base)))
    abort("InductiveUnion: invalid suspended frame tag")


def _bottom_up_fold_impl[
    S: InductiveUnion, H: FoldHandler, M: _MemoStore, memoize: Bool, only_shared: Bool
](
    root: S, mut handler: H, mut memo: M
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result where M.Val == downcast[H, FoldHandler].Result:
    """Canonical flat-frame bottom-up fold loop: fixed-arity fast path or general cursor loop."""
    comptime if _StructuralFields[S].fixed():
        return _bottom_up_fold_fixed[S, H, M, memoize, only_shared](root, handler, memo)
    comptime R = downcast[H, FoldHandler].Result
    comptime val_cap = _small_inline_cap[R, _SMALL_STACK_DEFAULT]()
    var frames = _SmallStack[_FoldFrame[S, memoize], _SMALL_STACK_DEFAULT]()
    var results = _SmallStack[R, val_cap]()
    var current = Pointer(to=root).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
    var current_has_key = False
    var current_key = 0
    _root_key[S, memoize, only_shared](root, current_has_key, current_key)
    var next_node = current
    var next_has_key = False
    var next_key = 0
    while True:
        while True:
            comptime if memoize:
                if current_has_key:
                    var cached = memo.lookup(current_key)
                    if cached:
                        results.push(rebind_var[R](cached.take()))
                        break
            var ctor = current[].tag()
            var base = len(results)
            var pushed = False
            var matched = False
            comptime for i in range(S.Cases.count):
                if ctor == i:
                    matched = True
                    ref payload = current[].get[i]()
                    var early = handler.enter(payload)
                    if early:
                        var res = early.take()
                        comptime if memoize:
                            if current_has_key:
                                memo.store(current_key, rebind[M.Val](res))
                        results.push(res^)
                    else:
                        comptime if not _has_case_children[S.Child, S.Cases.Case[i]]():
                            var res = handler.fold(payload, results.empty_span())
                            comptime if memoize:
                                if current_has_key:
                                    memo.store(current_key, rebind[M.Val](res))
                            results.push(res^)
                        else:
                            var field = 0
                            var sub = 0
                            if _next_child_in_case[S, S.Cases.Case[i], memoize, only_shared](
                                payload, field, sub, next_node, next_has_key, next_key
                            ):
                                frames.push(
                                    _FoldFrame[S, memoize](
                                        current, ctor, field, sub, base, current_has_key, current_key
                                    )
                                )
                                current = next_node
                                current_has_key = next_has_key
                                current_key = next_key
                                pushed = True
                            else:
                                var res = handler.fold(payload, results.empty_span())
                                comptime if memoize:
                                    if current_has_key:
                                        memo.store(current_key, rebind[M.Val](res))
                                results.push(res^)
                    break
            if not matched:
                abort("InductiveUnion: invalid case tag")
            if not pushed:
                break
        while True:
            if not frames:
                return results.pop()
            ref top = frames.top()
            var maybe_res = _resume_step[S, H, memoize, only_shared](
                top, handler, results, next_node, next_has_key, next_key
            )
            if not maybe_res:
                current = next_node
                current_has_key = next_has_key
                current_key = next_key
                break
            var res = maybe_res.take()
            comptime if memoize:
                if rebind[Bool](top.has_memo):
                    memo.store(rebind[Int](top.memo_key), rebind[M.Val](res))
            var base = top.base
            frames.drop()
            results.shrink(base)
            results.push(res^)


@always_inline
def _fold_unmemoized[S: InductiveUnion, H: FoldHandler, caller: String](
    root: S, mut handler: H
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    comptime admitted = _admit_inductive[S, caller]()
    comptime if admitted:
        comptime R = downcast[H, FoldHandler].Result
        var no_memo = _LocalMemo[R, _NoMemo, False]()
        return _bottom_up_fold_impl[S, H, _LocalMemo[R, _NoMemo, False], False, True](root, handler, no_memo)
    else:
        abort(caller + ": requirements not satisfied")


@always_inline
def _fold_memoized[S: InductiveUnion, H: FoldHandler, caller: String](
    root: S, mut handler: H
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    comptime admitted = _admit_inductive[S, caller]()
    comptime ident_ok = conforms_to(S.Child, Identifiable)
    comptime assert ident_ok, caller + ": InductiveUnion.Child must conform to Identifiable"
    comptime copy_ok = conforms_to(downcast[H, FoldHandler].Result, Copyable)
    comptime assert copy_ok, caller + ": FoldHandler.Result must be Copyable"
    comptime if admitted and ident_ok and copy_ok:
        comptime R = downcast[H, FoldHandler].Result
        if _is_strict_tree(root):
            var no_memo = _LocalMemo[R, _NoMemo, False]()
            return _bottom_up_fold_impl[S, H, _LocalMemo[R, _NoMemo, False], False, True](root, handler, no_memo)
        comptime Memo = downcast[R, Copyable & Deinitable]
        var memo = _LocalMemo[R, Memo, True]()
        return _bottom_up_fold_impl[S, H, _LocalMemo[R, Memo, True], True, True](root, handler, memo)
    else:
        abort(caller + ": requirements not satisfied")


@always_inline
def _fold_memoized_scratch[S: InductiveUnion, H: FoldHandler, Memo: Copyable & Deinitable, caller: String](
    root: S, mut handler: H, mut scratch: GraphScratch[Memo], keep_memo: Bool
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    comptime admitted = _admit_inductive[S, caller]()
    comptime ident_ok = conforms_to(S.Child, Identifiable)
    comptime assert ident_ok, caller + ": InductiveUnion.Child must conform to Identifiable"
    comptime R = downcast[H, FoldHandler].Result
    comptime memo_ok = R == Memo
    comptime assert memo_ok, caller + ": GraphScratch element type must equal FoldHandler.Result"
    comptime if admitted and ident_ok and memo_ok:
        if not keep_memo:
            scratch.clear()
        var memo = _ScratchMemo[R, Memo](scratch)
        return _bottom_up_fold_impl[S, H, _ScratchMemo[R, Memo], True, False](root, handler, memo)
    else:
        abort(caller + ": requirements not satisfied")


def bottom_up_fold[S: InductiveUnion, H: FoldHandler & Deinitable](
    root: S, var handler: H
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    """Fold `root` bottom-up in constant native stack space, consuming an owned `handler`.

    Every structural child occurrence is folded in declaration order before
    `handler.fold` receives the parent's borrowed constructor and a `Span` of
    its child results (unless `handler.enter` short-circuits the subtree).
    Traversal uses inline small-buffer stacks (zero heap allocation for depth <= 64)
    and compact flat cursor frames (16 bytes for fixed-arity unions, 24 bytes with
    `List`/`Optional`/`Array` children) with zero reference-count traffic.

    Examples:
        ```mojo
        var size = bottom_up_fold(tree, Size())
        assert_equal(size, 3)
        ```

    See also:
        `docs/examples/graph_traversal.mojo`

    Parameters:
        S: The `InductiveUnion` value type (`S.Child.Target` must equal `S`).
        H: The `FoldHandler` implementation.

    Args:
        root: The root value to fold, borrowed.
        handler: The fold algebra, moved in (convenient for stateless or temporary handlers).

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `handler.enter` or `handler.fold` raises; nothing when `H.Error` is `Never`.
    """
    return _fold_unmemoized[S, H, "bottom_up_fold"](root, handler)


def bottom_up_fold_mut[S: InductiveUnion, H: FoldHandler](
    root: S, mut handler: H
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    """Fold `root` bottom-up with a mutable `handler` so caller-visible state survives the fold.

    Shares the same borrowed inline-stack implementation as `bottom_up_fold`
    without consuming `handler`, avoiding interior mutability for stateful
    algebras such as counters, interners, or diagnostic collectors.

    Parameters:
        S: The `InductiveUnion` value type (`S.Child.Target` must equal `S`).
        H: The `FoldHandler` implementation.

    Args:
        root: The root value to fold, borrowed.
        handler: The fold algebra, borrowed mutably.

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `handler.enter` or `handler.fold` raises; nothing when `H.Error` is `Never`.
    """
    return _fold_unmemoized[S, H, "bottom_up_fold_mut"](root, handler)


def bottom_up_fold_memoized[S: InductiveUnion, H: FoldHandler & Deinitable](
    root: S, var handler: H
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    """Fold a shared `InductiveUnion` DAG bottom-up, evaluating each shared child at most once.

    Uses the same borrowed inline-stack traversal as `bottom_up_fold`, caching
    results for shared `S.Child` handles (`shared()` is true) under `identity()`
    for the duration of this invocation. Strict-tree `Node` values automatically
    elide the memo table. Requires `S.Child` to conform to `Identifiable` and
    `H.Result` to conform to `Copyable`.

    Parameters:
        S: An `InductiveUnion` whose `Child` conforms to `Identifiable` and targets `S`.
        H: A `FoldHandler` whose `Result` conforms to `Copyable`.

    Args:
        root: The root value to fold, borrowed.
        handler: The fold algebra, moved in.

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `handler.enter` or `handler.fold` raises; nothing when `H.Error` is `Never`.
    """
    return _fold_memoized[S, H, "bottom_up_fold_memoized"](root, handler)


def bottom_up_fold_memoized[
    S: InductiveUnion, H: FoldHandler & Deinitable, Memo: Copyable & Deinitable
](
    root: S,
    var handler: H,
    mut scratch: GraphScratch[Memo],
    keep_memo: Bool = False,
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    """Fold a shared `InductiveUnion` DAG bottom-up using a reusable `GraphScratch[Memo]`.

    Reuses `scratch` with O(1) generation clearing for zero heap allocation per
    call once warmed (depth <= 64). Pass `keep_memo=True` to retain cached
    results across multiple roots in a shared forest.

    Parameters:
        S: An `InductiveUnion` whose `Child` conforms to `Identifiable` and targets `S`.
        H: A `FoldHandler` whose `Result` equals `Memo`.
        Memo: The memoized result type stored in `scratch`.

    Args:
        root: The root value to fold, borrowed.
        handler: The fold algebra, moved in.
        scratch: Reusable generation-stamped memo workspace.
        keep_memo: When True, retain entries already in `scratch` instead of clearing first.

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `handler.enter` or `handler.fold` raises; nothing when `H.Error` is `Never`.
    """
    return _fold_memoized_scratch[S, H, Memo, "bottom_up_fold_memoized"](root, handler, scratch, keep_memo)


def bottom_up_fold_memoized_mut[S: InductiveUnion, H: FoldHandler](
    root: S, mut handler: H
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    """Memoized bottom-up DAG fold with a mutable `handler` whose state remains observable afterward.

    Shares the same implementation and requirements as
    `bottom_up_fold_memoized`, borrowing `handler` mutably. Note that shared
    children are folded at most once per invocation, so handler side effects
    run once per cached shared node rather than once per structural occurrence.

    Parameters:
        S: An `InductiveUnion` whose `Child` conforms to `Identifiable` and targets `S`.
        H: A `FoldHandler` whose `Result` conforms to `Copyable`.

    Args:
        root: The root value to fold, borrowed.
        handler: The fold algebra, borrowed mutably.

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `handler.enter` or `handler.fold` raises; nothing when `H.Error` is `Never`.
    """
    return _fold_memoized[S, H, "bottom_up_fold_memoized_mut"](root, handler)


def bottom_up_fold_memoized_mut[
    S: InductiveUnion, H: FoldHandler, Memo: Copyable & Deinitable
](
    root: S,
    mut handler: H,
    mut scratch: GraphScratch[Memo],
    keep_memo: Bool = False,
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    """Memoized bottom-up DAG fold with a mutable `handler` and reusable `GraphScratch[Memo]`.

    Parameters:
        S: An `InductiveUnion` whose `Child` conforms to `Identifiable` and targets `S`.
        H: A `FoldHandler` whose `Result` equals `Memo`.
        Memo: The memoized result type stored in `scratch`.

    Args:
        root: The root value to fold, borrowed.
        handler: The fold algebra, borrowed mutably.
        scratch: Reusable generation-stamped memo workspace.
        keep_memo: When True, retain entries already in `scratch` instead of clearing first.

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `handler.enter` or `handler.fold` raises; nothing when `H.Error` is `Never`.
    """
    return _fold_memoized_scratch[S, H, Memo, "bottom_up_fold_memoized_mut"](root, handler, scratch, keep_memo)


# ----------------------------------------------------------------- stateful top-down + bottom-up fold

struct _StatefulFoldFrame[S: InductiveUnion, State: Copyable & Deinitable, memoize: Bool](Movable):
    var node: Pointer[Self.S, ImmUntrackedOrigin]
    var state: Self.State
    var base: Int
    var sub: UInt32
    var child_idx: UInt32
    var ctor: UInt16
    var field: UInt16
    var has_memo: _MemoFlag[Self.memoize]
    var skey: _MemoWord[Self.memoize, UInt64]
    var nkey: _MemoWord[Self.memoize, UInt64]

    @always_inline
    def __init__(
        out self,
        node: Pointer[Self.S, ImmUntrackedOrigin],
        var state: Self.State,
        ctor: Int,
        field: Int,
        sub: Int,
        child_idx: Int,
        base: Int,
        has_memo: Bool,
        skey: UInt64,
        nkey: UInt64,
    ):
        self.node = node
        self.state = state^
        self.base = base
        self.sub = UInt32(sub)
        self.child_idx = UInt32(child_idx)
        self.ctor = UInt16(ctor)
        self.field = UInt16(field)
        comptime if Self.memoize:
            self.has_memo = rebind_var[_MemoFlag[Self.memoize]](has_memo)
            self.skey = rebind_var[_MemoWord[Self.memoize, UInt64]](skey)
            self.nkey = rebind_var[_MemoWord[Self.memoize, UInt64]](nkey)
        else:
            self.has_memo = rebind_var[_MemoFlag[Self.memoize]](_NoMemo())
            self.skey = rebind_var[_MemoWord[Self.memoize, UInt64]](_NoMemo())
            self.nkey = rebind_var[_MemoWord[Self.memoize, UInt64]](_NoMemo())


def _stateful_fold_impl[
    S: InductiveUnion, H: StatefulFoldHandler, M: _GenMemoStore, memoize: Bool, only_shared: Bool
](
    root: S, mut handler: H, initial_state: H.State, mut memo: M
) raises downcast[H, StatefulFoldHandler].Error -> downcast[H, StatefulFoldHandler].Result where M.Val == downcast[H, StatefulFoldHandler].Result:
    comptime R = downcast[H, StatefulFoldHandler].Result
    comptime St = downcast[H, StatefulFoldHandler].State
    comptime Frame = _StatefulFoldFrame[S, St, memoize]
    comptime frame_cap = _small_inline_cap[Frame, _SMALL_STACK_DEFAULT]()
    comptime val_cap = _small_inline_cap[R, _SMALL_STACK_DEFAULT]()
    var frames = _SmallStack[Frame, frame_cap]()
    var results = _SmallStack[R, val_cap]()
    var current = Pointer(to=root).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
    var cur_state = initial_state.copy()
    var current_has_key = False
    var current_key = 0
    _root_key[S, memoize, only_shared](root, current_has_key, current_key)
    var next_node = current
    var next_has_key = False
    var next_key = 0
    while True:
        while True:
            var skey = UInt64(0)
            var nkey = UInt64(0)
            comptime if memoize:
                if current_has_key:
                    skey = handler.state_key(cur_state)
                    nkey = UInt64(current_key)
                    var cached = memo.get(skey, nkey)
                    if cached:
                        results.push(rebind_var[R](cached.take()))
                        break
            var ctor = current[].tag()
            var base = len(results)
            var pushed = False
            var matched = False
            comptime for i in range(S.Cases.count):
                if ctor == i:
                    matched = True
                    ref payload = current[].get[i]()
                    var early = handler.enter(payload, cur_state)
                    if early:
                        var res = early.take()
                        comptime if memoize:
                            if current_has_key:
                                memo.put(skey, nkey, rebind[M.Val](res))
                        results.push(res^)
                    else:
                        comptime if not _has_case_children[S.Child, S.Cases.Case[i]]():
                            var res = handler.fold(payload, cur_state, results.empty_span())
                            comptime if memoize:
                                if current_has_key:
                                    memo.put(skey, nkey, rebind[M.Val](res))
                            results.push(res^)
                        else:
                            var field = 0
                            var sub = 0
                            if _next_child_in_case[S, S.Cases.Case[i], memoize, only_shared](
                                payload, field, sub, next_node, next_has_key, next_key
                            ):
                                var cs0 = handler.child_state(payload, cur_state, 0)
                                frames.push(
                                    Frame(
                                        current, cur_state^, ctor, field, sub, 1, base, current_has_key, skey, nkey
                                    )
                                )
                                current = next_node
                                cur_state = cs0^
                                current_has_key = next_has_key
                                current_key = next_key
                                pushed = True
                            else:
                                var res = handler.fold(payload, cur_state, results.empty_span())
                                comptime if memoize:
                                    if current_has_key:
                                        memo.put(skey, nkey, rebind[M.Val](res))
                                results.push(res^)
                    break
            if not matched:
                abort("InductiveUnion: invalid case tag")
            if not pushed:
                break
        while True:
            if not frames:
                return results.pop()
            ref top = frames.top()
            var ctor = Int(top.ctor)
            var field = Int(top.field)
            var sub = Int(top.sub)
            var cidx = Int(top.child_idx)
            var descended = False
            var matched = False
            comptime for i in range(S.Cases.count):
                comptime if _has_case_children[S.Child, S.Cases.Case[i]]():
                    if ctor == i:
                        matched = True
                        ref payload = top.node[].get[i]()
                        if _next_child_in_case[S, S.Cases.Case[i], memoize, only_shared](
                            payload, field, sub, next_node, next_has_key, next_key
                        ):
                            top.field = UInt16(field)
                            top.sub = UInt32(sub)
                            top.child_idx = UInt32(cidx + 1)
                            cur_state = handler.child_state(payload, top.state, cidx)
                            current = next_node
                            current_has_key = next_has_key
                            current_key = next_key
                            descended = True
                        else:
                            var res = handler.fold(payload, top.state, results.span_from(top.base))
                            comptime if memoize:
                                if rebind[Bool](top.has_memo):
                                    memo.put(
                                        rebind[UInt64](top.skey),
                                        rebind[UInt64](top.nkey),
                                        rebind[M.Val](res),
                                    )
                            var base = top.base
                            frames.drop()
                            results.shrink(base)
                            results.push(res^)
                        break
            if not matched:
                abort("InductiveUnion: invalid suspended frame tag")
            if descended:
                break


@always_inline
def _stateful_unmemoized[S: InductiveUnion, H: StatefulFoldHandler, caller: String](
    root: S, mut handler: H, initial_state: H.State
) raises downcast[H, StatefulFoldHandler].Error -> downcast[H, StatefulFoldHandler].Result:
    comptime admitted = _admit_inductive[S, caller]()
    comptime if admitted:
        comptime R = downcast[H, StatefulFoldHandler].Result
        var no_memo = _LocalGenMemo[R, _NoMemo, False]()
        return _stateful_fold_impl[S, H, _LocalGenMemo[R, _NoMemo, False], False, True](
            root, handler, initial_state, no_memo
        )
    else:
        abort(caller + ": requirements not satisfied")


@always_inline
def _stateful_memoized[S: InductiveUnion, H: StatefulFoldHandler, caller: String](
    root: S, mut handler: H, initial_state: H.State
) raises downcast[H, StatefulFoldHandler].Error -> downcast[H, StatefulFoldHandler].Result:
    comptime admitted = _admit_inductive[S, caller]()
    comptime ident_ok = conforms_to(S.Child, Identifiable)
    comptime assert ident_ok, caller + ": InductiveUnion.Child must conform to Identifiable"
    comptime R = downcast[H, StatefulFoldHandler].Result
    comptime copy_ok = conforms_to(R, Copyable)
    comptime assert copy_ok, caller + ": StatefulFoldHandler.Result must be Copyable"
    comptime if admitted and ident_ok and copy_ok:
        if _is_strict_tree(root):
            var no_memo = _LocalGenMemo[R, _NoMemo, False]()
            return _stateful_fold_impl[S, H, _LocalGenMemo[R, _NoMemo, False], False, True](
                root, handler, initial_state, no_memo
            )
        comptime Memo = downcast[R, Copyable & Deinitable]
        var memo = _LocalGenMemo[R, Memo, True]()
        return _stateful_fold_impl[S, H, _LocalGenMemo[R, Memo, True], True, True](
            root, handler, initial_state, memo
        )
    else:
        abort(caller + ": requirements not satisfied")


@always_inline
def _stateful_memoized_scratch[
    S: InductiveUnion, H: StatefulFoldHandler, Memo: Copyable & Deinitable, caller: String
](
    root: S, mut handler: H, initial_state: H.State, mut scratch: GraphScratch[Memo], keep_memo: Bool
) raises downcast[H, StatefulFoldHandler].Error -> downcast[H, StatefulFoldHandler].Result:
    comptime admitted = _admit_inductive[S, caller]()
    comptime ident_ok = conforms_to(S.Child, Identifiable)
    comptime assert ident_ok, caller + ": InductiveUnion.Child must conform to Identifiable"
    comptime R = downcast[H, StatefulFoldHandler].Result
    comptime memo_ok = R == Memo
    comptime assert memo_ok, caller + ": GraphScratch element type must equal StatefulFoldHandler.Result"
    comptime if admitted and ident_ok and memo_ok:
        if not keep_memo:
            scratch.clear()
        var memo = _ScratchGenMemo[R, Memo](scratch)
        return _stateful_fold_impl[S, H, _ScratchGenMemo[R, Memo], True, False](
            root, handler, initial_state, memo
        )
    else:
        abort(caller + ": requirements not satisfied")


def stateful_fold[S: InductiveUnion, H: StatefulFoldHandler & Deinitable](
    root: S, var handler: H, initial_state: H.State
) raises downcast[H, StatefulFoldHandler].Error -> downcast[H, StatefulFoldHandler].Result:
    """Fold `root` bottom-up with top-down propagated `State`, consuming an owned `handler`.

    Parameters:
        S: The `InductiveUnion` value type.
        H: The `StatefulFoldHandler` implementation.

    Args:
        root: The root value to fold, borrowed.
        handler: The stateful fold algebra, moved in.
        initial_state: Top-down state at `root`.

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `enter`, `child_state`, or `fold` raises.
    """
    return _stateful_unmemoized[S, H, "stateful_fold"](root, handler, initial_state)


def stateful_fold_mut[S: InductiveUnion, H: StatefulFoldHandler](
    root: S, mut handler: H, initial_state: H.State
) raises downcast[H, StatefulFoldHandler].Error -> downcast[H, StatefulFoldHandler].Result:
    """Fold `root` bottom-up with top-down `State` and a mutable `handler`.

    Parameters:
        S: The `InductiveUnion` value type.
        H: The `StatefulFoldHandler` implementation.

    Args:
        root: The root value to fold, borrowed.
        handler: The stateful fold algebra, borrowed mutably.
        initial_state: Top-down state at `root`.

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `enter`, `child_state`, or `fold` raises.
    """
    return _stateful_unmemoized[S, H, "stateful_fold_mut"](root, handler, initial_state)


def stateful_fold_memoized[S: InductiveUnion, H: StatefulFoldHandler & Deinitable](
    root: S, var handler: H, initial_state: H.State
) raises downcast[H, StatefulFoldHandler].Error -> downcast[H, StatefulFoldHandler].Result:
    """Fold a shared `InductiveUnion` DAG with `(state_key, identity)` memoization.

    Parameters:
        S: An `InductiveUnion` whose `Child` conforms to `Identifiable`.
        H: A `StatefulFoldHandler` whose `Result` conforms to `Copyable`.

    Args:
        root: The root value to fold, borrowed.
        handler: The stateful fold algebra, moved in.
        initial_state: Top-down state at `root`.

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `enter`, `child_state`, or `fold` raises.
    """
    return _stateful_memoized[S, H, "stateful_fold_memoized"](root, handler, initial_state)


def stateful_fold_memoized[
    S: InductiveUnion, H: StatefulFoldHandler & Deinitable, Memo: Copyable & Deinitable
](
    root: S,
    var handler: H,
    initial_state: H.State,
    mut scratch: GraphScratch[Memo],
    keep_memo: Bool = False,
) raises downcast[H, StatefulFoldHandler].Error -> downcast[H, StatefulFoldHandler].Result:
    """Fold a shared `InductiveUnion` DAG with `(state_key, identity)` memoization in `scratch`.

    Parameters:
        S: An `InductiveUnion` whose `Child` conforms to `Identifiable`.
        H: A `StatefulFoldHandler` whose `Result` equals `Memo`.
        Memo: The memoized result type stored in `scratch`.

    Args:
        root: The root value to fold, borrowed.
        handler: The stateful fold algebra, moved in.
        initial_state: Top-down state at `root`.
        scratch: Reusable generation-stamped memo workspace.
        keep_memo: When True, retain entries already in `scratch` instead of clearing first.

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `enter`, `child_state`, or `fold` raises.
    """
    return _stateful_memoized_scratch[S, H, Memo, "stateful_fold_memoized"](
        root, handler, initial_state, scratch, keep_memo
    )


def stateful_fold_memoized_mut[S: InductiveUnion, H: StatefulFoldHandler](
    root: S, mut handler: H, initial_state: H.State
) raises downcast[H, StatefulFoldHandler].Error -> downcast[H, StatefulFoldHandler].Result:
    """Fold a shared `InductiveUnion` DAG with `(state_key, identity)` memoization and a mutable `handler`.

    Parameters:
        S: An `InductiveUnion` whose `Child` conforms to `Identifiable`.
        H: A `StatefulFoldHandler` whose `Result` conforms to `Copyable`.

    Args:
        root: The root value to fold, borrowed.
        handler: The stateful fold algebra, borrowed mutably.
        initial_state: Top-down state at `root`.

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `enter`, `child_state`, or `fold` raises.
    """
    return _stateful_memoized[S, H, "stateful_fold_memoized_mut"](root, handler, initial_state)


def stateful_fold_memoized_mut[
    S: InductiveUnion, H: StatefulFoldHandler, Memo: Copyable & Deinitable
](
    root: S,
    mut handler: H,
    initial_state: H.State,
    mut scratch: GraphScratch[Memo],
    keep_memo: Bool = False,
) raises downcast[H, StatefulFoldHandler].Error -> downcast[H, StatefulFoldHandler].Result:
    """Fold a shared `InductiveUnion` DAG with `(state_key, identity)` memoization, mutable `handler`, and `scratch`.

    Parameters:
        S: An `InductiveUnion` whose `Child` conforms to `Identifiable`.
        H: A `StatefulFoldHandler` whose `Result` equals `Memo`.
        Memo: The memoized result type stored in `scratch`.

    Args:
        root: The root value to fold, borrowed.
        handler: The stateful fold algebra, borrowed mutably.
        initial_state: Top-down state at `root`.
        scratch: Reusable generation-stamped memo workspace.
        keep_memo: When True, retain entries already in `scratch` instead of clearing first.

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `enter`, `child_state`, or `fold` raises.
    """
    return _stateful_memoized_scratch[S, H, Memo, "stateful_fold_memoized_mut"](
        root, handler, initial_state, scratch, keep_memo
    )


# ----------------------------------------------------------------- structural equality (DAG-safe)

def _all_non_child_fields_equatable[S: InductiveUnion]() -> Bool:
    """Whether every non-child payload/field across all constructors of `S` conforms to `Equatable`."""
    comptime for i in range(S.Cases.count):
        comptime C = S.Cases.Case[i]
        comptime if _shape_of[S.Child, C]() != _FIELD:
            pass
        elif not reflect[C].is_struct() or _is_std_opaque[C]():
            comptime if not conforms_to(C, Equatable):
                return False
        else:
            comptime Fs = reflect[C].field_types()
            comptime for f in range(reflect[C].field_count()):
                comptime if _shape_of[S.Child, Fs[f]]() == _FIELD:
                    comptime if not conforms_to(Fs[f], Equatable):
                        return False
    return True


struct _EqPair[S: InductiveUnion, memoize: Bool](Movable):
    var pa: Pointer[Self.S, ImmUntrackedOrigin]
    var pb: Pointer[Self.S, ImmUntrackedOrigin]
    var a_shared: _MemoFlag[Self.memoize]
    var b_shared: _MemoFlag[Self.memoize]

    @always_inline
    def __init__(
        out self,
        pa: Pointer[Self.S, ImmUntrackedOrigin],
        pb: Pointer[Self.S, ImmUntrackedOrigin],
        a_shared: Bool,
        b_shared: Bool,
    ):
        self.pa = pa
        self.pb = pb
        comptime if Self.memoize:
            self.a_shared = rebind_var[_MemoFlag[Self.memoize]](a_shared)
            self.b_shared = rebind_var[_MemoFlag[Self.memoize]](b_shared)
        else:
            self.a_shared = rebind_var[_MemoFlag[Self.memoize]](_NoMemo())
            self.b_shared = rebind_var[_MemoFlag[Self.memoize]](_NoMemo())


@always_inline
def _push_child_pair[S: InductiveUnion, memoize: Bool, cap: Int](
    ref ca: S.Child,
    ref cb: S.Child,
    parent_a_shared: Bool,
    parent_b_shared: Bool,
    mut seen: _LazyGenMemo[UInt8, memoize],
    mut pending: _SmallStack[_EqPair[S, memoize], cap],
):
    comptime if conforms_to(S.Child, Identifiable):
        ref ia = rebind[downcast[S.Child, Identifiable]](ca)
        ref ib = rebind[downcast[S.Child, Identifiable]](cb)
        var ida = ia.identity()
        var idb = ib.identity()
        if ida == idb:
            return
        comptime if memoize:
            var na = parent_a_shared or ia.shared()
            var nb = parent_b_shared or ib.shared()
            if na and nb:
                var lo = UInt64(ida if ida < idb else idb)
                var hi = UInt64(idb if ida < idb else ida)
                if not seen.insert_if_absent(lo, hi, UInt8(1)):
                    return
            pending.push(_EqPair[S, memoize](_deref_ptr[S](ca), _deref_ptr[S](cb), na, nb))
            return
    pending.push(_EqPair[S, memoize](_deref_ptr[S](ca), _deref_ptr[S](cb), False, False))


@always_inline
def _compare_slot[S: InductiveUnion, T: AnyType, memoize: Bool, cap: Int](
    ref sa: T,
    ref sb: T,
    parent_a_shared: Bool,
    parent_b_shared: Bool,
    mut seen: _LazyGenMemo[UInt8, memoize],
    mut pending: _SmallStack[_EqPair[S, memoize], cap],
) -> Bool:
    comptime shape = _shape_of[S.Child, T]()
    comptime if shape == _FIELD:
        comptime Eq = downcast[T, Equatable]
        return rebind[Eq](sa) == rebind[Eq](sb)
    elif shape == _ONE:
        _push_child_pair[S, memoize](
            rebind[S.Child](sa), rebind[S.Child](sb), parent_a_shared, parent_b_shared, seen, pending
        )
    elif shape == _MANY:
        ref la = rebind[List[S.Child]](sa)
        ref lb = rebind[List[S.Child]](sb)
        if len(la) != len(lb):
            return False
        for k in range(len(la)):
            _push_child_pair[S, memoize](
                la.unsafe_get(k), lb.unsafe_get(k), parent_a_shared, parent_b_shared, seen, pending
            )
    elif shape == _MAYBE:
        ref ma = rebind[Optional[S.Child]](sa)
        ref mb = rebind[Optional[S.Child]](sb)
        if Bool(ma) != Bool(mb):
            return False
        if ma:
            _push_child_pair[S, memoize](
                ma.unsafe_value(), mb.unsafe_value(), parent_a_shared, parent_b_shared, seen, pending
            )
    elif shape == _FIXED:
        comptime N = _array_len[S.Child, T]()
        ref aa = rebind[Array[S.Child, N]](sa)
        ref ab = rebind[Array[S.Child, N]](sb)
        for k in range(N):
            _push_child_pair[S, memoize](aa[k], ab[k], parent_a_shared, parent_b_shared, seen, pending)
    return True


@always_inline
def _compare_case[S: InductiveUnion, C: AnyType, memoize: Bool, cap: Int](
    ref a: C,
    ref b: C,
    parent_a_shared: Bool,
    parent_b_shared: Bool,
    mut seen: _LazyGenMemo[UInt8, memoize],
    mut pending: _SmallStack[_EqPair[S, memoize], cap],
) -> Bool:
    """Compare non-child payload/fields of `C` and enqueue child pairs (short-circuiting identical/seen pairs)."""
    comptime if _shape_of[S.Child, C]() != _FIELD or not reflect[C].is_struct() or _is_std_opaque[C]():
        return _compare_slot[S, C, memoize](a, b, parent_a_shared, parent_b_shared, seen, pending)
    comptime Fs = reflect[C].field_types()
    comptime for f in range(reflect[C].field_count()):
        if not _compare_slot[S, Fs[f], memoize](
            reflect[C].field_ref[f](a),
            reflect[C].field_ref[f](b),
            parent_a_shared,
            parent_b_shared,
            seen,
            pending,
        ):
            return False
    return True


def _structural_eq_impl[S: InductiveUnion, memoize: Bool](a: S, b: S) -> Bool:
    var pa0 = Pointer(to=a).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
    var pb0 = Pointer(to=b).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
    if pa0 == pb0:
        return True
    var pending = _SmallStack[_EqPair[S, memoize], _SMALL_STACK_DEFAULT]()
    var seen = _LazyGenMemo[UInt8, memoize]()
    pending.push(_EqPair[S, memoize](pa0, pb0, False, False))
    while pending:
        var pair = pending.pop()
        var pa = pair.pa
        var pb = pair.pb
        if pa == pb:
            continue
        var tag_a = pa[].tag()
        if tag_a != pb[].tag():
            return False
        var a_sh = False
        var b_sh = False
        comptime if memoize:
            a_sh = rebind[Bool](pair.a_shared)
            b_sh = rebind[Bool](pair.b_shared)
        var matched = False
        comptime for i in range(S.Cases.count):
            if tag_a == i:
                matched = True
                if not _compare_case[S, S.Cases.Case[i], memoize](
                    pa[].get[i](), pb[].get[i](), a_sh, b_sh, seen, pending
                ):
                    return False
                break
        if not matched:
            abort("InductiveUnion: invalid case tag")
    return True


def structural_eq[S: InductiveUnion](a: S, b: S) -> Bool:
    """Compare two `InductiveUnion` values structurally in constant native stack space.

    Compares active constructor tags and all non-child fields (`Equatable`)
    iteratively using borrowed pointers and an inline small-buffer stack with
    zero reference-count traffic. When `S` or `S.Child` conforms to
    `Identifiable`, equal identities short-circuit immediately and separately-built
    shared DAGs lazily memoize visited `(id_a, id_b)` pairs so isomorphic DAGs
    compare in polynomial time without allocating on unshared trees.

    Examples:
        ```mojo
        var other = Node[Tree](Branch(Node[Tree](Leaf(5)), Node[Tree](Leaf(7))))
        assert_true(structural_eq(tree, other))
        ```

    See also:
        `docs/examples/graph_traversal.mojo`

    Parameters:
        S: An `InductiveUnion` (`S.Child.Target == S`) whose non-child fields conform to `Equatable`.

    Args:
        a: The first value, borrowed.
        b: The second value, borrowed.

    Returns:
        True when `a` and `b` are structurally equal.
    """
    comptime admitted = _admit_inductive[S, "structural_eq"]()
    comptime eq_ok = _all_non_child_fields_equatable[S]()
    comptime assert eq_ok, "structural_eq: every non-child constructor field must conform to Equatable"
    comptime if admitted and eq_ok:
        comptime if conforms_to(S, Identifiable):
            if rebind[downcast[S, Identifiable]](a).identity() == rebind[downcast[S, Identifiable]](b).identity():
                return True
        comptime if conforms_to(S.Child, Identifiable):
            if _is_strict_tree(a) or _is_strict_tree(b):
                return _structural_eq_impl[S, False](a, b)
            return _structural_eq_impl[S, True](a, b)
        return _structural_eq_impl[S, False](a, b)
    else:
        abort("structural_eq: requirements not satisfied")


# ----------------------------------------------------------------- structural hashing (DAG-safe)

def _all_non_child_fields_hashable[S: InductiveUnion]() -> Bool:
    """Whether every non-child payload/field across all constructors of `S` conforms to `Hashable`."""
    comptime for i in range(S.Cases.count):
        comptime C = S.Cases.Case[i]
        comptime if _shape_of[S.Child, C]() != _FIELD:
            pass
        elif not reflect[C].is_struct() or _is_std_opaque[C]():
            comptime if not conforms_to(C, Hashable):
                return False
        else:
            comptime Fs = reflect[C].field_types()
            comptime for f in range(reflect[C].field_count()):
                comptime if _shape_of[S.Child, Fs[f]]() == _FIELD:
                    comptime if not conforms_to(Fs[f], Hashable):
                        return False
    return True


def _case_tag_of[L: CaseList, C: AnyType]() -> Int:
    comptime for i in range(L.count):
        comptime if L.Case[i] == C:
            return i
    return -1


@always_inline
def _mix64(x: UInt64) -> UInt64:
    var z = x + UInt64(0x9E3779B97F4A7C15)
    z = (z ^ (z >> UInt64(30))) * UInt64(0xBF58476D1CE4E5B9)
    z = (z ^ (z >> UInt64(27))) * UInt64(0x94D049BB133111EB)
    return z ^ (z >> UInt64(31))


@always_inline
def _combine_hash(acc: UInt64, val: UInt64) -> UInt64:
    return _mix64(acc ^ _mix64(val))


@always_inline
def _hash_slot[S: InductiveUnion, T: AnyType](
    ref slot: T, children: Span[UInt64, _], mut cidx: Int, mut h: UInt64
):
    comptime shape = _shape_of[S.Child, T]()
    comptime if shape == _FIELD:
        comptime H = downcast[T, Hashable]
        h = _combine_hash(h, hash(rebind[H](slot)))
    elif shape == _ONE:
        h = _combine_hash(h, children[cidx])
        cidx += 1
    elif shape == _MANY:
        var n = len(rebind[List[S.Child]](slot))
        h = _combine_hash(h, UInt64(n))
        for _ in range(n):
            h = _combine_hash(h, children[cidx])
            cidx += 1
    elif shape == _MAYBE:
        ref maybe = rebind[Optional[S.Child]](slot)
        if maybe:
            h = _combine_hash(h, UInt64(1))
            h = _combine_hash(h, children[cidx])
            cidx += 1
        else:
            h = _combine_hash(h, UInt64(0))
    elif shape == _FIXED:
        comptime N = _array_len[S.Child, T]()
        h = _combine_hash(h, UInt64(N))
        for _ in range(N):
            h = _combine_hash(h, children[cidx])
            cidx += 1


struct _StructuralHashHandler[S: InductiveUnion](FoldHandler):
    comptime Result = UInt64

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[UInt64, _]) -> UInt64:
        comptime tag = _case_tag_of[Self.S.Cases, C]()
        var h = _mix64(UInt64(tag) + UInt64(1))
        var cidx = 0
        comptime if _shape_of[Self.S.Child, C]() != _FIELD or not reflect[C].is_struct() or _is_std_opaque[C]():
            _hash_slot[Self.S, C](payload, children, cidx, h)
            return h
        comptime Fs = reflect[C].field_types()
        comptime for f in range(reflect[C].field_count()):
            _hash_slot[Self.S, Fs[f]](reflect[C].field_ref[f](payload), children, cidx, h)
        return h


def structural_hash[S: InductiveUnion](value: S) -> UInt64:
    """Compute a deterministic structural hash of `value` in constant native stack space.

    Combines constructor tags, non-child field hashes (`Hashable`), container
    shapes, and child hashes bottom-up. Two structurally equal values always
    produce the same hash regardless of internal sharing topology
    (`structural_eq(a, b)` implies `structural_hash(a) == structural_hash(b)`).
    When `S.Child` conforms to `Identifiable`, shared sub-DAGs are memoized
    automatically (and strict trees elide the memo table).

    Examples:
        ```mojo
        var other = Node[Tree](Branch(Node[Tree](Leaf(5)), Node[Tree](Leaf(7))))
        assert_true(structural_eq(tree, other))
        assert_equal(structural_hash(tree), structural_hash(other))
        ```

    See also:
        `docs/examples/graph_traversal.mojo`

    Parameters:
        S: An `InductiveUnion` whose non-child constructor fields conform to `Hashable`.

    Args:
        value: The value to hash, borrowed.

    Returns:
        A `UInt64` structural hash of `value`.
    """
    comptime admitted = _admit_inductive[S, "structural_hash"]()
    comptime hash_ok = _all_non_child_fields_hashable[S]()
    comptime assert hash_ok, "structural_hash: every non-child constructor field must conform to Hashable"
    comptime if admitted and hash_ok:
        comptime if conforms_to(S.Child, Identifiable):
            return bottom_up_fold_memoized(value, _StructuralHashHandler[S]())
        else:
            return bottom_up_fold(value, _StructuralHashHandler[S]())
    else:
        abort("structural_hash: requirements not satisfied")
