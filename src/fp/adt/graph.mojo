"""Arena- and context-backed iterative DAG traversals with reusable scratch memoization.

`GraphView`, `GraphVisitor`, `GraphFoldHandler`, `GraphScratch`, `dag_visit`,
`dag_visit_memoized`, `dag_fold`, and `dag_fold_memoized` extend `fp.adt`'s
iterative traversal engine to graphs whose nodes are non-owning arena indices
or external-view references (such as `UInt64` handles into a columnar store)
where reading children requires the arena context and may raise a typed error.

Design properties:
- Zero heap allocation on depth <= 64 via `_SmallStack` and O(1) generation-stamped
  reusable memo tables in `GraphScratch`.
- Pre-order pruning (`GraphVisitor.visit -> Bool` and `GraphFoldHandler.enter -> Optional[Result]`)
  runs before reading children or descending into subtrees.
- Composite 2-word `(state_key, node_key)` memoization supports context-dependent
  traversals such as binder-depth or environment-indexed walks.
- Exact typed error propagation combining `GraphView.Error` and handler `Error`.
"""
from std.builtin.rebind import downcast, rebind_var
from std.os import abort
from fp._internal.errors import _CommonError, _CommonErrorCompatible, _ErrorCompatible, _propagate_error
from fp.adt.protocols import Value
from fp.adt._memo import _GenMemoTable, _MEMO_INIT_CAP, _NoMemo, _MemoWord
from fp.adt._stack import _SMALL_STACK_DEFAULT, _SmallStack, _small_inline_cap


trait GraphView:
    """Read-only view over an arena- or context-backed directed acyclic graph.

    Unlike `InductiveUnion` (whose `ChildHandle.deref` is self-contained and
    infallible), `GraphView` resolves lightweight copyable `Node` handles
    through the graph context itself and allows child reads to raise a typed
    error (`Error`, defaulting to `Never`).
    """

    comptime Node: Copyable & Deinitable
    """The lightweight node handle type (for example `Int`, `UInt32`, or `UInt64`)."""
    comptime Error: Value = Never
    """The error type raised by `child_count` and `child`; `Never` when reads cannot fail."""

    def node_key(self, node: Self.Node) -> UInt64:
        """Return a unique stable `UInt64` identity for `node` within this graph.

        Args:
            node: The node handle.

        Returns:
            A unique `UInt64` key identifying `node`.
        """
        ...

    def child_count(self, node: Self.Node) raises Self.Error -> Int:
        """Return the number of outgoing structural children of `node`.

        Args:
            node: The parent node handle.

        Returns:
            The child count (>= 0).

        Raises:
            `Error` if reading the graph fails.
        """
        ...

    def child(self, node: Self.Node, index: Int) raises Self.Error -> Self.Node:
        """Return the `index`-th child of `node` (`0 <= index < child_count(node)`).

        Args:
            node: The parent node handle.
            index: Zero-based child position.

        Returns:
            The child node handle.

        Raises:
            `Error` if reading the graph fails.
        """
        ...


trait GraphVisitor:
    """Pre-order visitor with pruning over a `GraphView`."""

    comptime Node: Copyable & Deinitable
    """The node handle type matching `GraphView.Node`."""
    comptime Error: Value = Never
    """The error type raised by `visit`; `Never` for a non-raising visitor."""

    def visit(mut self, node: Self.Node) raises Self.Error -> Bool:
        """Inspect `node` in pre-order and decide whether to descend into its children.

        Args:
            node: The current node handle.

        Returns:
            True to descend into `node`'s children (left to right), False to prune this subtree.

        Raises:
            `Error` on failure, stopping traversal immediately.
        """
        ...

    @always_inline
    def should_stop(self) -> Bool:
        """Return True to halt the entire traversal immediately after `visit` returns.

        Defaults to False; override for search predicates that stop as soon as a
        match or counterexample is found.

        Returns:
            True to stop traversal immediately, False to continue.
        """
        return False


trait GraphFoldHandler:
    """Bottom-up fold algebra over a `GraphView`, with optional pre-order pruning and propagated state.

    Override `enter` to short-circuit or prune subtrees before reading their
    children (for example using metadata flags or cached facts). For stateless
    folds leave `State = NoneType` (the default); for context-dependent folds
    (such as binder depth or type environment) set `State`, `state_key`, and
    `child_state`.
    """

    comptime Node: Copyable & Deinitable
    """The node handle type matching `GraphView.Node`."""
    comptime Result: Value
    """The folded result type produced for every node."""
    comptime State: Copyable & Deinitable = NoneType
    """Top-down state propagated to children; `NoneType` for stateless folds."""
    comptime Error: Value = Never
    """The error type raised by `enter`, `child_state`, and `fold`; `Never` when infallible."""

    @always_inline
    def state_key(self, state: Self.State) -> UInt64:
        """Return a `UInt64` memo-key component for `state`.

        Combined with `GraphView.node_key(node)` into a 2-word exact memo key
        `(state_key(state), node_key(node))`. Defaults to `0` for stateless folds.

        Args:
            state: The current top-down state.

        Returns:
            A `UInt64` uniquely identifying `state` for memoization.
        """
        return UInt64(0)

    @always_inline
    def enter(mut self, node: Self.Node, state: Self.State) raises Self.Error -> Optional[Self.Result]:
        """Optional pre-order hook called before reading `node`'s children.

        Return `Optional(result)` to prune this subtree immediately without
        calling `child_count`, `child`, or `fold`, or `None` (the default) to
        descend normally.

        Args:
            node: The current node handle.
            state: The top-down state at `node`.

        Returns:
            An immediate result to prune this subtree, or `None` to descend.

        Raises:
            `Error` on failure, unwinding pending frames and partial results.
        """
        return None

    @always_inline
    def child_state(
        self, node: Self.Node, state: Self.State, index: Int, child: Self.Node
    ) raises Self.Error -> Self.State:
        """Compute the top-down state passed to `child` at `index`.

        Defaults to forwarding `state` unchanged.

        Args:
            node: The parent node handle.
            state: The parent's top-down state.
            index: Zero-based child position.
            child: The child node handle.

        Returns:
            The state for descending into `child`.

        Raises:
            `Error` on failure.
        """
        return state.copy()

    def fold(
        mut self, node: Self.Node, state: Self.State, children: Span[Self.Result, _]
    ) raises Self.Error -> Self.Result:
        """Combine `node`, its `state`, and its already-folded `children` into a result.

        Args:
            node: The current node handle.
            state: The top-down state at `node`.
            children: Borrowed `Span` of folded child results in index order.

        Returns:
            The folded result for `node`.

        Raises:
            `Error` on failure, unwinding pending frames and partial results.
        """
        ...


struct GraphScratch[V: Copyable & Deinitable = UInt8](Movable, Sized):
    """Reusable generation-stamped memo workspace for zero-allocation-per-call DAG traversals.

    Pass the same `GraphScratch` across repeated `dag_visit_memoized` or
    `dag_fold_memoized` calls to avoid heap allocation once warmed: `clear()`
    advances a 32-bit generation counter in O(1) without freeing or zeroing the
    backing arrays.

    Examples:
        ```mojo
        var scratch = GraphScratch[Int](64)
        var cached = dag_fold_memoized(graph, 2, counter, scratch)
        assert_equal(cached, occurrences)
        ```

    See also:
        `docs/examples/graph_traversal.mojo`

    Parameters:
        V: The memoized value type (`UInt8` for `dag_visit_memoized`, or `H.Result` for `dag_fold_memoized`).
    """

    var _memo: _GenMemoTable[Self.V]

    def __init__(out self, initial_capacity: Int = _MEMO_INIT_CAP):
        """Allocate a reusable scratch workspace with power-of-two capacity at least `initial_capacity`.

        Args:
            initial_capacity: Minimum initial slot count (rounded up to a power of two, at least 64).
        """
        self._memo = _GenMemoTable[Self.V](initial_capacity)

    @always_inline
    def _begin(mut self, keep_memo: Bool):
        if not keep_memo:
            self.clear()

    @always_inline
    def clear(mut self):
        """Clear all memo entries in O(1) while retaining allocated capacity."""
        self._memo.clear()

    @always_inline
    def __len__(self) -> Int:
        """Return the number of live memo entries in the current generation.

        Returns:
            The active entry count (0 immediately after construction or `clear()`).
        """
        return self._memo._len

    @always_inline
    def capacity(self) -> Int:
        """Return the current slot capacity of the memo table.

        Returns:
            The allocated slot count (a power of two).
        """
        return self._memo._cap

    @always_inline
    def bytes_used(self) -> Int:
        """Return the heap bytes currently allocated by the memo table.

        Returns:
            Total allocated bytes across the key, stamp, and value buffers.
        """
        return self._memo.bytes_used()


# ----------------------------------------------------------------- error forwarding helpers

@always_inline
def _graph_child_count[G: GraphView, E: Value](
    graph: G, node: G.Node
) raises E -> Int:
    comptime assert _ErrorCompatible[E, G.Error]
    try:
        return graph.child_count(node)
    except err:
        comptime assert _ErrorCompatible[E, type_of(err)]
        _propagate_error[E](err^)


@always_inline
def _graph_child[G: GraphView, E: Value](
    graph: G, node: G.Node, index: Int
) raises E -> G.Node:
    comptime assert _ErrorCompatible[E, G.Error]
    try:
        return graph.child(node, index)
    except err:
        comptime assert _ErrorCompatible[E, type_of(err)]
        _propagate_error[E](err^)


@always_inline
def _visitor_visit[V: GraphVisitor, E: Value](
    mut visitor: V, node: V.Node
) raises E -> Bool:
    comptime assert _ErrorCompatible[E, V.Error]
    try:
        return visitor.visit(node)
    except err:
        comptime assert _ErrorCompatible[E, type_of(err)]
        _propagate_error[E](err^)


@always_inline
def _handler_enter[H: GraphFoldHandler, E: Value](
    mut handler: H, node: H.Node, state: H.State
) raises E -> Optional[H.Result]:
    comptime assert _ErrorCompatible[E, H.Error]
    try:
        return handler.enter(node, state)
    except err:
        comptime assert _ErrorCompatible[E, type_of(err)]
        _propagate_error[E](err^)


@always_inline
def _handler_child_state[H: GraphFoldHandler, E: Value](
    handler: H, node: H.Node, state: H.State, index: Int, child: H.Node
) raises E -> H.State:
    comptime assert _ErrorCompatible[E, H.Error]
    try:
        return handler.child_state(node, state, index, child)
    except err:
        comptime assert _ErrorCompatible[E, type_of(err)]
        _propagate_error[E](err^)


@always_inline
def _handler_fold[H: GraphFoldHandler, E: Value](
    mut handler: H, node: H.Node, state: H.State, children: Span[H.Result, _]
) raises E -> H.Result:
    comptime assert _ErrorCompatible[E, H.Error]
    try:
        return handler.fold(node, state, children)
    except err:
        comptime assert _ErrorCompatible[E, type_of(err)]
        _propagate_error[E](err^)


# Non-memoized walks have neither a table allocation nor a Copyable
# requirement on a fold result. Only the memoized branch uses Memo.
comptime _WalkScratch[memoize: Bool, Memo: Copyable & Deinitable]: Value = GraphScratch[Memo] if memoize else _NoMemo


# ----------------------------------------------------------------- pre-order DAG visit

def _dag_visit_impl[G: GraphView, V: GraphVisitor, E: Value, memoize: Bool](
    graph: G,
    root: G.Node,
    mut visitor: V,
    mut scratch: _WalkScratch[memoize, UInt8],
    keep_memo: Bool,
) raises E:
    comptime if memoize:
        scratch._begin(keep_memo)
    comptime stack_cap = _small_inline_cap[G.Node, _SMALL_STACK_DEFAULT]()
    var pending = _SmallStack[G.Node, stack_cap]()
    pending.push(root.copy())
    while pending:
        var node = pending.pop()
        var key = UInt64(0)
        comptime if memoize:
            key = graph.node_key(node)
            if scratch._memo.contains(UInt64(0), key):
                continue
        var descend = _visitor_visit[V, E](visitor, rebind[V.Node](node))
        comptime if memoize:
            scratch._memo.put(UInt64(0), key, UInt8(1))
        if visitor.should_stop():
            return
        if descend:
            var count = _graph_child_count[G, E](graph, node)
            debug_assert[assert_mode="safe"](count >= 0, "dag_visit: GraphView.child_count must be non-negative")
            var idx = count
            while idx > 0:
                idx -= 1
                var c = _graph_child[G, E](graph, node, idx)
                comptime if memoize:
                    if scratch._memo.contains(UInt64(0), graph.node_key(c)):
                        continue
                pending.push(c^)


def dag_visit[G: GraphView, V: GraphVisitor](
    graph: G, root: G.Node, mut visitor: V
) raises _CommonError[G.Error, V.Error]:
    """Visit nodes reachable from `root` in `graph` in left-to-right pre-order without memoization.

    Uses an inline small-buffer stack (zero heap allocation for depth <= 64).
    Returning `False` from `visitor.visit` prunes the current node's children.

    Examples:
        ```mojo
        var graph = Levels()
        var record = Record(List[Int]())
        dag_visit(graph, 2, record)
        assert_equal(record.order, [2, 1, 0, 0, 1, 0, 0])
        ```

    See also:
        `docs/examples/graph_traversal.mojo`

    Parameters:
        G: The `GraphView` implementation.
        V: The `GraphVisitor` implementation (`V.Node` must equal `G.Node`).

    Args:
        graph: The arena or graph view, borrowed.
        root: Starting node handle.
        visitor: The pre-order visitor, borrowed mutably.

    Raises:
        The common error of `G.Error` and `V.Error` if `graph` or `visitor` raises.
    """
    comptime node_ok = G.Node == V.Node
    comptime assert node_ok, "dag_visit: GraphVisitor.Node must equal GraphView.Node"
    comptime err_ok = _CommonErrorCompatible[G.Error, V.Error]
    comptime assert err_ok, "dag_visit: GraphView.Error and GraphVisitor.Error must be compatible"
    comptime if node_ok and err_ok:
        var scratch = _NoMemo()
        _dag_visit_impl[G, V, _CommonError[G.Error, V.Error], False](graph, root, visitor, scratch, False)


def dag_visit_memoized[G: GraphView, V: GraphVisitor](
    graph: G,
    root: G.Node,
    mut visitor: V,
    mut scratch: GraphScratch[UInt8],
    keep_memo: Bool = False,
) raises _CommonError[G.Error, V.Error]:
    """Visit every distinct node reachable from `root` in a shared `GraphView` DAG in pre-order.

    Uses `scratch` for O(1) generation-stamped deduplication by `graph.node_key`
    and an inline small-buffer stack, achieving zero heap allocations per call
    once `scratch` is warmed and depth <= 64.

    Parameters:
        G: The `GraphView` implementation.
        V: The `GraphVisitor` implementation (`V.Node` must equal `G.Node`).

    Args:
        graph: The arena or graph view, borrowed.
        root: Starting node handle.
        visitor: The pre-order visitor, borrowed mutably.
        scratch: Reusable generation-stamped workspace.
        keep_memo: When True, retain entries already in `scratch` instead of clearing first.

    Raises:
        The common error of `G.Error` and `V.Error` if `graph` or `visitor` raises.
    """
    comptime node_ok = G.Node == V.Node
    comptime assert node_ok, "dag_visit_memoized: GraphVisitor.Node must equal GraphView.Node"
    comptime err_ok = _CommonErrorCompatible[G.Error, V.Error]
    comptime assert err_ok, "dag_visit_memoized: GraphView.Error and GraphVisitor.Error must be compatible"
    comptime if node_ok and err_ok:
        _dag_visit_impl[G, V, _CommonError[G.Error, V.Error], True](graph, root, visitor, scratch, keep_memo)


# ----------------------------------------------------------------- bottom-up DAG fold

struct _GraphFoldFrame[Node: Copyable & Deinitable, State: Copyable & Deinitable, memoize: Bool](Movable):
    var node: Self.Node
    var state: Self.State
    comptime Key = _MemoWord[Self.memoize, UInt64]
    var skey: Self.Key
    var nkey: Self.Key
    var arity: Int
    var next_child: Int
    var base: Int

    @always_inline
    def __init__(
        out self,
        var node: Self.Node,
        var state: Self.State,
        skey: UInt64,
        nkey: UInt64,
        arity: Int,
        next_child: Int,
        base: Int,
    ):
        self.node = node^
        self.state = state^
        comptime if Self.memoize:
            self.skey = rebind_var[Self.Key](skey)
            self.nkey = rebind_var[Self.Key](nkey)
        else:
            self.skey = rebind_var[Self.Key](_NoMemo())
            self.nkey = rebind_var[Self.Key](_NoMemo())
        self.arity = arity
        self.next_child = next_child
        self.base = base


def _dag_fold_loop[
    G: GraphView, H: GraphFoldHandler, Memo: Copyable & Deinitable, E: Value, memoize: Bool
](
    graph: G,
    root: G.Node,
    mut handler: H,
    initial_state: H.State,
    mut scratch: _WalkScratch[memoize, Memo],
) raises E -> H.Result:
    comptime Frame = _GraphFoldFrame[G.Node, H.State, memoize]
    comptime frame_cap = _small_inline_cap[Frame, _SMALL_STACK_DEFAULT]()
    comptime val_cap = _small_inline_cap[H.Result, _SMALL_STACK_DEFAULT]()
    var frames = _SmallStack[Frame, frame_cap]()
    var results = _SmallStack[H.Result, val_cap]()
    var cur_node = root.copy()
    var cur_state = initial_state.copy()
    while True:
        while True:
            var skey = UInt64(0)
            var nkey = UInt64(0)
            comptime if memoize:
                skey = handler.state_key(cur_state)
                nkey = graph.node_key(cur_node)
                if scratch._memo.is_visiting(skey, nkey):
                    abort("dag_fold_memoized: cycle detected in GraphView")
                var cached = scratch._memo.get(skey, nkey)
                if cached:
                    results.push(rebind_var[H.Result](cached.take()))
                    break
            var early = _handler_enter[H, E](handler, rebind[H.Node](cur_node), cur_state)
            if early:
                var res = early.take()
                comptime if memoize:
                    scratch._memo.put(skey, nkey, rebind[Memo](res).copy())
                results.push(res^)
                break
            var arity = _graph_child_count[G, E](graph, cur_node)
            debug_assert[assert_mode="safe"](arity >= 0, "dag_fold: GraphView.child_count must be non-negative")
            if arity <= 0:
                var res = _handler_fold[H, E](
                    handler, rebind[H.Node](cur_node), cur_state, results.empty_span()
                )
                comptime if memoize:
                    scratch._memo.put(skey, nkey, rebind[Memo](res).copy())
                results.push(res^)
                break
            comptime if memoize:
                if not scratch._memo.mark_visiting(skey, nkey):
                    abort("dag_fold_memoized: cycle detected in GraphView")
            var base = len(results)
            var c0 = _graph_child[G, E](graph, cur_node, 0)
            var cs0 = _handler_child_state[H, E](
                handler, rebind[H.Node](cur_node), cur_state, 0, rebind[H.Node](c0)
            )
            frames.push(Frame(cur_node^, cur_state^, skey, nkey, arity, 1, base))
            cur_node = c0^
            cur_state = cs0^
        while True:
            if not frames:
                return results.pop()
            ref top = frames.top()
            if top.next_child < top.arity:
                var idx = top.next_child
                top.next_child = idx + 1
                var ck = _graph_child[G, E](graph, top.node, idx)
                var csk = _handler_child_state[H, E](
                    handler, rebind[H.Node](top.node), top.state, idx, rebind[H.Node](ck)
                )
                cur_node = ck^
                cur_state = csk^
                break
            var res = _handler_fold[H, E](
                handler, rebind[H.Node](top.node), top.state, results.span_from(top.base)
            )
            comptime if memoize:
                scratch._memo.put(rebind[UInt64](top.skey), rebind[UInt64](top.nkey), rebind[Memo](res).copy())
            var base = top.base
            frames.drop()
            results.shrink(base)
            results.push(res^)


def _dag_fold_impl[
    G: GraphView, H: GraphFoldHandler, Memo: Copyable & Deinitable, E: Value, memoize: Bool
](
    graph: G,
    root: G.Node,
    mut handler: H,
    initial_state: H.State,
    mut scratch: _WalkScratch[memoize, Memo],
    keep_memo: Bool,
) raises E -> H.Result:
    comptime if memoize:
        scratch._begin(keep_memo)
        comptime if E == Never:
            return _dag_fold_loop[G, H, Memo, E, True](
                graph, root, handler, initial_state, rebind[_WalkScratch[True, Memo]](scratch)
            )
        else:
            try:
                return _dag_fold_loop[G, H, Memo, E, True](
                    graph, root, handler, initial_state, rebind[_WalkScratch[True, Memo]](scratch)
                )
            except err:
                scratch._memo.clear_all_visiting()
                _propagate_error[E](err^)
    else:
        return _dag_fold_loop[G, H, Memo, E, False](
            graph, root, handler, initial_state, rebind[_WalkScratch[False, Memo]](scratch)
        )


def dag_fold[G: GraphView, H: GraphFoldHandler](
    graph: G, root: G.Node, mut handler: H, initial_state: H.State
) raises _CommonError[G.Error, H.Error] -> H.Result:
    """Fold `root` bottom-up over `graph` with propagated top-down state and pre-order pruning.

    Uses inline small-buffer stacks (zero heap allocation for depth <= 64).
    Does not memoize shared nodes; use `dag_fold_memoized` for shared DAGs.

    Examples:
        ```mojo
        var counter = Size()
        var occurrences = dag_fold(graph, 2, counter)
        assert_equal(occurrences, 7)
        ```

    See also:
        `docs/examples/graph_traversal.mojo`

    Parameters:
        G: The `GraphView` implementation.
        H: The `GraphFoldHandler` implementation (`H.Node` must equal `G.Node`).

    Args:
        graph: The arena or graph view, borrowed.
        root: Starting node handle.
        handler: The fold algebra, borrowed mutably.
        initial_state: Top-down state at `root`.

    Returns:
        The folded result for `root`.

    Raises:
        The common error of `G.Error` and `H.Error` if `graph` or `handler` raises.
    """
    comptime node_ok = G.Node == H.Node
    comptime assert node_ok, "dag_fold: GraphFoldHandler.Node must equal GraphView.Node"
    comptime err_ok = _CommonErrorCompatible[G.Error, H.Error]
    comptime assert err_ok, "dag_fold: GraphView.Error and GraphFoldHandler.Error must be compatible"
    comptime if node_ok and err_ok:
        var scratch = _NoMemo()
        return _dag_fold_impl[G, H, UInt8, _CommonError[G.Error, H.Error], False](
            graph, root, handler, initial_state, scratch, False
        )
    else:
        from std.os import abort
        abort("dag_fold: requirements not satisfied")


def dag_fold[G: GraphView, H: GraphFoldHandler](
    graph: G, root: G.Node, mut handler: H
) raises _CommonError[G.Error, H.Error] -> H.Result where H.State == NoneType:
    """Fold `root` bottom-up over `graph` for a stateless `GraphFoldHandler` (`State == NoneType`).

    Parameters:
        G: The `GraphView` implementation.
        H: A stateless `GraphFoldHandler` (`H.State == NoneType`, `H.Node == G.Node`).

    Args:
        graph: The arena or graph view, borrowed.
        root: Starting node handle.
        handler: The fold algebra, borrowed mutably.

    Returns:
        The folded result for `root`.

    Raises:
        The common error of `G.Error` and `H.Error` if `graph` or `handler` raises.
    """
    var none_state = NoneType()
    return dag_fold[G, H](graph, root, handler, rebind[H.State](none_state))


def dag_fold_memoized[G: GraphView, H: GraphFoldHandler, Memo: Copyable & Deinitable](
    graph: G,
    root: G.Node,
    mut handler: H,
    initial_state: H.State,
    mut scratch: GraphScratch[Memo],
    keep_memo: Bool = False,
) raises _CommonError[G.Error, H.Error] -> H.Result:
    """Fold a shared `GraphView` DAG bottom-up with composite `(state_key, node_key)` memoization.

    Reuses `scratch` across calls with O(1) generation clearing and inline
    small-buffer stacks for zero heap allocation per call once warmed (depth <= 64).
    Requires `H.Result` to equal `Memo` (and therefore conform to `Copyable`).

    Parameters:
        G: The `GraphView` implementation.
        H: The `GraphFoldHandler` implementation (`H.Node == G.Node`, `H.Result == Memo`).
        Memo: The memoized result type stored in `scratch`.

    Args:
        graph: The arena or graph view, borrowed.
        root: Starting node handle.
        handler: The fold algebra, borrowed mutably.
        initial_state: Top-down state at `root`.
        scratch: Reusable generation-stamped memo workspace.
        keep_memo: When True, retain entries already in `scratch` instead of clearing first.

    Returns:
        The folded result for `root`.

    Raises:
        The common error of `G.Error` and `H.Error` if `graph` or `handler` raises.
    """
    comptime node_ok = G.Node == H.Node
    comptime assert node_ok, "dag_fold_memoized: GraphFoldHandler.Node must equal GraphView.Node"
    comptime err_ok = _CommonErrorCompatible[G.Error, H.Error]
    comptime assert err_ok, "dag_fold_memoized: GraphView.Error and GraphFoldHandler.Error must be compatible"
    comptime memo_ok = H.Result == Memo
    comptime assert memo_ok, "dag_fold_memoized: GraphScratch element type must equal GraphFoldHandler.Result"
    comptime if node_ok and err_ok and memo_ok:
        return _dag_fold_impl[G, H, Memo, _CommonError[G.Error, H.Error], True](
            graph, root, handler, initial_state, scratch, keep_memo
        )
    else:
        from std.os import abort
        abort("dag_fold_memoized: requirements not satisfied")


def dag_fold_memoized[G: GraphView, H: GraphFoldHandler, Memo: Copyable & Deinitable](
    graph: G,
    root: G.Node,
    mut handler: H,
    mut scratch: GraphScratch[Memo],
    keep_memo: Bool = False,
) raises _CommonError[G.Error, H.Error] -> H.Result where H.State == NoneType:
    """Fold a shared `GraphView` DAG bottom-up for a stateless `GraphFoldHandler` (`State == NoneType`).

    Parameters:
        G: The `GraphView` implementation.
        H: A stateless `GraphFoldHandler` (`H.State == NoneType`, `H.Node == G.Node`, `H.Result == Memo`).
        Memo: The memoized result type stored in `scratch`.

    Args:
        graph: The arena or graph view, borrowed.
        root: Starting node handle.
        handler: The fold algebra, borrowed mutably.
        scratch: Reusable generation-stamped memo workspace.
        keep_memo: When True, retain entries already in `scratch` instead of clearing first.

    Returns:
        The folded result for `root`.

    Raises:
        The common error of `G.Error` and `H.Error` if `graph` or `handler` raises.
    """
    var none_state = NoneType()
    return dag_fold_memoized[G, H, Memo](
        graph, root, handler, rebind[H.State](none_state), scratch, keep_memo
    )
