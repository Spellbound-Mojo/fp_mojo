"""Generic Tier 1 inductive algorithms over any `InductiveUnion`.

These algorithms depend only on `fp.adt.protocols` and private traversal/memo
helpers: they have no knowledge of `Node`, `Choice`, `Indirect`, or `Owned`.
Traversal borrows nodes directly through `ChildHandle.deref` without copying
handles or touching reference counts, using inline small-buffer stacks (`_SmallStack`,
zero heap allocation for depth <= 64) and typed error propagation.
"""
from std.builtin.rebind import downcast, rebind_var
from std.os import abort
from fp.adt.protocols import Identifiable, InductiveUnion, Value
from fp.adt._memo import _LazyMemo, _MemoWord, _NoMemo
from fp.adt._reclaim import _FIELD, _MANY, _MAYBE, _ONE, _has_child_fields, _shape_of
from fp.adt._stack import _SMALL_STACK_DEFAULT, _SmallStack, _small_inline_cap


trait BorrowVisitor:
    """Receives each active constructor of an `InductiveUnion` by immutable borrow.

    Implement `visit` generically over constructor structs `C: Value` and
    branch on `C` at compile time (`comptime if C == ...`), or inspect fields
    reflectively. Payloads are never copied, so move-only fields are supported.
    Override `should_descend` to prune subtrees without visiting their children.
    `Error` defaults to `Never` for non-raising visitors; set `comptime Error`
    to propagate a typed error and short-circuit traversal on the first raise.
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
            `Self.Error` on failure, stopping traversal immediately.
        """
        ...

    @always_inline
    def should_descend[C: Value](mut self, ref payload: C) raises Self.Error -> Bool:
        """Decide whether to descend into the structural children of `payload`.

        Called immediately after `visit(payload)` on constructors that have
        structural child fields. The default returns `True` and optimizes away
        when not overridden.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: An immutable reference to the active constructor.

        Returns:
            True to visit structural children, False to prune this subtree.

        Raises:
            `Self.Error` on failure, stopping traversal immediately.
        """
        return True


trait FoldHandler:
    """Combines a borrowed constructor payload with its already-folded child results.

    Child results arrive in declaration-order traversal of `Self.Child`,
    `List[Self.Child]`, and `Optional[Self.Child]` fields as a borrowed `Span`.
    Payloads are never copied, so move-only fields are supported. `fold` takes
    `mut self` so stateful algebras need no interior mutability, and `Error`
    defaults to `Never` for non-raising folds. Override `enter` to prune or
    short-circuit subtrees before descending into their children.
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
            `Self.Error` on failure, unwinding pending frames and partial results.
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
            `Self.Error` on failure, unwinding pending frames and partial results.
        """
        ...


# ----------------------------------------------------------------- borrowed flat traversal

comptime _MemoFlag[memoize: Bool]: Value = Bool if memoize else _NoMemo


@always_inline
def _deref_ptr[S: InductiveUnion](ref child: S.Child) -> Pointer[S, ImmUntrackedOrigin]:
    """Borrow the target `S` behind `child` without copying handles or updating refcounts."""
    return Pointer(to=rebind[S](child.deref())).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()


@always_inline
def _record_child[S: InductiveUnion, memoize: Bool](
    ref child: S.Child,
    mut out_node: Pointer[S, ImmUntrackedOrigin],
    mut out_has_key: Bool,
    mut out_key: Int,
):
    out_node = _deref_ptr[S](child)
    comptime if memoize:
        ref ident = rebind[downcast[S.Child, Identifiable]](child)
        out_has_key = ident.shared()
        out_key = ident.identity() if out_has_key else 0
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
def _push_visit_child[S: InductiveUnion, memoize: Bool, cap: Int](
    ref child: S.Child, mut pending: _SmallStack[_VisitItem[S, memoize], cap]
):
    var node = _deref_ptr[S](child)
    var has_key = False
    var key = 0
    _record_child[S, memoize](child, node, has_key, key)
    pending.push(_VisitItem[S, memoize](node, has_key, key))


@always_inline
def _push_children_reversed[S: InductiveUnion, C: AnyType, memoize: Bool, cap: Int](
    ref payload: C, mut pending: _SmallStack[_VisitItem[S, memoize], cap]
):
    """Push borrowed pointers to structural children in reverse order for left-to-right DFS."""
    comptime fields = reflect[C].field_types()
    comptime count = reflect[C].field_count()
    comptime for fr in range(count):
        comptime f = count - 1 - fr
        comptime shape = _shape_of[S.Child, fields[f]]()
        comptime if shape == _ONE:
            _push_visit_child[S, memoize](
                rebind[S.Child](reflect[C].field_ref[f](payload)), pending
            )
        elif shape == _MANY:
            ref items = rebind[List[S.Child]](reflect[C].field_ref[f](payload))
            var idx = len(items)
            while idx > 0:
                idx -= 1
                _push_visit_child[S, memoize](items.unsafe_get(idx), pending)
        elif shape == _MAYBE:
            ref maybe = rebind[Optional[S.Child]](reflect[C].field_ref[f](payload))
            if maybe:
                _push_visit_child[S, memoize](maybe.unsafe_value(), pending)


def _borrowed_visit_impl[S: InductiveUnion, V: BorrowVisitor, memoize: Bool](
    root: S, mut visitor: V
) raises downcast[V, BorrowVisitor].Error:
    var pending = _SmallStack[_VisitItem[S, memoize], _SMALL_STACK_DEFAULT]()
    var seen = _LazyMemo[UInt8, UInt8, memoize]()
    pending.push(
        _VisitItem[S, memoize](
            Pointer(to=root).as_imm().unsafe_origin_cast[ImmUntrackedOrigin](), False, 0
        )
    )
    while pending:
        var item = pending.pop()
        comptime if memoize:
            if rebind[Bool](item.has_memo):
                var key = rebind[Int](item.memo_key)
                if seen.lookup(key):
                    continue
                var marker = UInt8(1)
                seen.store(key, marker)
        var tag = item.node[].tag()
        var matched = False
        comptime for i in range(S.Cases.count):
            if tag == i:
                matched = True
                ref payload = item.node[].get[i]()
                visitor.visit(payload)
                comptime if _has_child_fields[S.Child, S.Cases.Case[i]]():
                    if visitor.should_descend(payload):
                        _push_children_reversed[S, S.Cases.Case[i], memoize](payload, pending)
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
    subtrees without visiting their children. If `visitor.visit` or
    `visitor.should_descend` raises, traversal stops immediately and propagates
    the error unchanged.

    Parameters:
        S: The `InductiveUnion` value type (`S.Child.Target` must equal `S`).
        V: The `BorrowVisitor` implementation.

    Args:
        root: The root value to visit, borrowed.
        visitor: The visitor receiving each active constructor in pre-order.

    Raises:
        `V.Error` if `visitor.visit` or `visitor.should_descend` raises; nothing when `V.Error` is `Never`.
    """
    comptime admitted = S.Child.Target == S
    comptime assert admitted, "borrowed_visit: InductiveUnion.Child.Target must equal Self"
    comptime if admitted:
        _borrowed_visit_impl[S, V, False](root, visitor)


def borrowed_visit_memoized[S: InductiveUnion, V: BorrowVisitor](
    root: S, mut visitor: V
) raises downcast[V, BorrowVisitor].Error:
    """Visit every distinct node reachable from a shared `InductiveUnion` DAG in pre-order.

    Shared `S.Child` handles (`shared()` is true) are recorded under
    `identity()` so each shared sub-DAG is visited at most once per invocation.
    Uses the same borrowed inline-stack loop and `should_descend` pruning as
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
    comptime target_ok = S.Child.Target == S
    comptime assert target_ok, "borrowed_visit_memoized: InductiveUnion.Child.Target must equal Self"
    comptime ident_ok = conforms_to(S.Child, Identifiable)
    comptime assert ident_ok, "borrowed_visit_memoized: InductiveUnion.Child must conform to Identifiable"
    comptime if target_ok and ident_ok:
        _borrowed_visit_impl[S, V, True](root, visitor)


# ----------------------------------------------------------------- compact fold frames

def _case_one_arity[S: InductiveUnion, i: Int]() -> Int:
    """Count of `_ONE` child fields in constructor `i`."""
    comptime C = S.Cases.Case[i]
    comptime Fs = reflect[C].field_types()
    var n = 0
    comptime for f in range(reflect[C].field_count()):
        comptime if _shape_of[S.Child, Fs[f]]() == _ONE:
            n += 1
    return n


def _case_one_field_at[S: InductiveUnion, i: Int, ord: Int]() -> Int:
    """Field index of the `ord`-th `_ONE` child field in constructor `i`."""
    comptime C = S.Cases.Case[i]
    comptime Fs = reflect[C].field_types()
    var seen = 0
    comptime for f in range(reflect[C].field_count()):
        comptime if _shape_of[S.Child, Fs[f]]() == _ONE:
            if seen == ord:
                return f
            seen += 1
    return -1


def _is_fixed_arity_union[S: InductiveUnion]() -> Bool:
    """Whether every constructor of `S` has only direct `_ONE` child fields (no `List`/`Optional`)."""
    comptime for i in range(S.Cases.count):
        comptime C = S.Cases.Case[i]
        comptime Fs = reflect[C].field_types()
        var ones = 0
        comptime for f in range(reflect[C].field_count()):
            comptime shape = _shape_of[S.Child, Fs[f]]()
            comptime if shape == _MANY or shape == _MAYBE:
                return False
            elif shape == _ONE:
                ones += 1
        if ones > 255:
            return False
    return True


def _union_leaf_mask[S: InductiveUnion]() -> UInt64:
    """Bitmask of leaf constructors (zero child fields) for `S.Cases.count <= 64`."""
    var mask = UInt64(0)
    comptime for i in range(S.Cases.count):
        comptime if i < 64 and _case_one_arity[S, i]() == 0:
            mask |= UInt64(1) << UInt64(i)
    return mask


@always_inline
def _is_union_leaf_tag[S: InductiveUnion](tag: Int) -> Bool:
    if tag < 0 or tag >= S.Cases.count:
        abort("InductiveUnion: invalid case tag")
    comptime if S.Cases.count <= 64:
        comptime mask = _union_leaf_mask[S]()
        return ((mask >> UInt64(tag)) & UInt64(1)) != 0
    comptime for i in range(S.Cases.count):
        if tag == i:
            return _case_one_arity[S, i]() == 0
    abort("InductiveUnion: invalid case tag")


struct _FastFoldFrame[S: InductiveUnion, memoize: Bool](Movable):
    """Compact fixed-arity fold frame: 16 bytes unmemoized, 24 bytes memoized."""

    var node: Pointer[Self.S, ImmUntrackedOrigin]
    var ctor: UInt16
    var ord: UInt8
    var has_memo: Bool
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
        self.has_memo = has_memo
        comptime if Self.memoize:
            self.memo_key = rebind_var[_MemoWord[Self.memoize]](memo_key)
        else:
            self.memo_key = rebind_var[_MemoWord[Self.memoize]](_NoMemo())


def _union_suspending_count[S: InductiveUnion]() -> Int:
    """Count of non-leaf constructors in `S` (for tag-dispatch elision on resume)."""
    var count = 0
    comptime for i in range(S.Cases.count):
        comptime if _case_one_arity[S, i]() > 0:
            count += 1
    return count


def _union_only_suspending[S: InductiveUnion]() -> Int:
    comptime for i in range(S.Cases.count):
        comptime if _case_one_arity[S, i]() > 0:
            return i
    return -1


@always_inline
def _fold_leaf_dispatch[S: InductiveUnion, H: FoldHandler, val_cap: Int](
    node: Pointer[S, ImmUntrackedOrigin],
    tag: Int,
    mut handler: H,
    results: _SmallStack[downcast[H, FoldHandler].Result, val_cap],
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    comptime for i in range(S.Cases.count):
        comptime if _case_one_arity[S, i]() == 0:
            if tag == i:
                ref payload = node[].get[i]()
                var early = handler.enter(payload)
                if early:
                    return early.take()
                return handler.fold(payload, results.empty_span())
    abort("InductiveUnion: invalid leaf tag")


@always_inline
def _descend_fixed[
    S: InductiveUnion, H: FoldHandler, Memo: Copyable & Deinitable, memoize: Bool, frame_cap: Int, val_cap: Int
](
    mut current: Pointer[S, ImmUntrackedOrigin],
    mut current_has_key: Bool,
    mut current_key: Int,
    mut frames: _SmallStack[_FastFoldFrame[S, memoize], frame_cap],
    results: _SmallStack[downcast[H, FoldHandler].Result, val_cap],
    mut memo: _LazyMemo[downcast[H, FoldHandler].Result, Memo, memoize],
    mut handler: H,
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    """Descend from `current` until a leaf, `enter` prune, or memo hit produces an `R` directly."""
    while True:
        comptime if memoize:
            if current_has_key:
                var cached = memo.lookup(current_key)
                if cached:
                    return cached.take()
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
                            memo.store(current_key, res)
                    return res^
                comptime arity = _case_one_arity[S, i]()
                comptime if arity == 0:
                    var res = handler.fold(payload, results.empty_span())
                    comptime if memoize:
                        if current_has_key:
                            memo.store(current_key, res)
                    return res^
                else:
                    comptime f0 = _case_one_field_at[S, i, 0]()
                    var next_node = current
                    var next_has_key = False
                    var next_key = 0
                    _record_child[S, memoize](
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
    S: InductiveUnion, H: FoldHandler, Memo: Copyable & Deinitable, memoize: Bool, val_cap: Int
](
    node: Pointer[S, ImmUntrackedOrigin],
    tag: Int,
    has_key: Bool,
    key: Int,
    mut memo: _LazyMemo[downcast[H, FoldHandler].Result, Memo, memoize],
    mut handler: H,
    results: _SmallStack[downcast[H, FoldHandler].Result, val_cap],
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    comptime if memoize:
        if has_key:
            var cached = memo.lookup(key)
            if cached:
                return cached.take()
            var val = _fold_leaf_dispatch[S, H](node, tag, handler, results)
            memo.store(key, val)
            return val^
    return _fold_leaf_dispatch[S, H](node, tag, handler, results)


@always_inline
def _complete_fixed_frame[
    S: InductiveUnion, R: Value, Memo: Copyable & Deinitable, memoize: Bool, frame_cap: Int
](
    mut frames: _SmallStack[_FastFoldFrame[S, memoize], frame_cap],
    mut memo: _LazyMemo[R, Memo, memoize],
    var res: R,
) -> Optional[R]:
    comptime if memoize:
        ref top = frames.top()
        if top.has_memo:
            memo.store(rebind[Int](top.memo_key), res)
    frames.drop()
    return Optional(res^)


@always_inline
def _resume_fixed_case[
    S: InductiveUnion, H: FoldHandler, Memo: Copyable & Deinitable, memoize: Bool, i: Int, frame_cap: Int, val_cap: Int
](
    mut frames: _SmallStack[_FastFoldFrame[S, memoize], frame_cap],
    mut results: _SmallStack[downcast[H, FoldHandler].Result, val_cap],
    var acc: downcast[H, FoldHandler].Result,
    mut current: Pointer[S, ImmUntrackedOrigin],
    mut current_has_key: Bool,
    mut current_key: Int,
    mut memo: _LazyMemo[downcast[H, FoldHandler].Result, Memo, memoize],
    mut handler: H,
) raises downcast[H, FoldHandler].Error -> Optional[downcast[H, FoldHandler].Result]:
    comptime R = downcast[H, FoldHandler].Result
    comptime arity = _case_one_arity[S, i]()
    ref top = frames.top()
    ref payload = top.node[].get[i]()
    comptime if arity == 1:
        var one: Array[R, 1] = [acc^]
        var res = handler.fold(payload, Span(one))
        return _complete_fixed_frame[S, R, Memo, memoize](frames, memo, res^)
    elif arity == 2:
        if top.ord == 1:
            comptime f1 = _case_one_field_at[S, i, 1]()
            var next_node = current
            var next_has_key = False
            var next_key = 0
            _record_child[S, memoize](
                rebind[S.Child](reflect[S.Cases.Case[i]].field_ref[f1](payload)),
                next_node,
                next_has_key,
                next_key,
            )
            var next_tag = next_node[].tag()
            if _is_union_leaf_tag[S](next_tag):
                var r_val = _fold_leaf_memoized[S, H, Memo, memoize](
                    next_node, next_tag, next_has_key, next_key, memo, handler, results
                )
                var pair: Array[R, 2] = [acc^, r_val^]
                var res = handler.fold(payload, Span(pair))
                return _complete_fixed_frame[S, R, Memo, memoize](frames, memo, res^)
            results.push(acc^)
            top.ord = UInt8(2)
            current = next_node
            current_has_key = next_has_key
            current_key = next_key
            return None
        var l_val = results.pop()
        var pair: Array[R, 2] = [l_val^, acc^]
        var res = handler.fold(payload, Span(pair))
        return _complete_fixed_frame[S, R, Memo, memoize](frames, memo, res^)
    else:
        var next_ord = Int(top.ord)
        if next_ord < arity:
            var next_node = current
            var next_has_key = False
            var next_key = 0
            comptime for ord in range(1, arity):
                if next_ord == ord:
                    comptime fk = _case_one_field_at[S, i, ord]()
                    _record_child[S, memoize](
                        rebind[S.Child](reflect[S.Cases.Case[i]].field_ref[fk](payload)),
                        next_node,
                        next_has_key,
                        next_key,
                    )
            var next_tag = next_node[].tag()
            if next_ord == arity - 1 and _is_union_leaf_tag[S](next_tag):
                var r_val = _fold_leaf_memoized[S, H, Memo, memoize](
                    next_node, next_tag, next_has_key, next_key, memo, handler, results
                )
                var base = len(results) - (arity - 2)
                results.push(acc^)
                results.push(r_val^)
                var res = handler.fold(payload, results.span_from(base))
                results.shrink(base)
                return _complete_fixed_frame[S, R, Memo, memoize](frames, memo, res^)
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
        return _complete_fixed_frame[S, R, Memo, memoize](frames, memo, res^)


@always_inline
def _resume_fixed_step[
    S: InductiveUnion, H: FoldHandler, Memo: Copyable & Deinitable, memoize: Bool, frame_cap: Int, val_cap: Int
](
    mut frames: _SmallStack[_FastFoldFrame[S, memoize], frame_cap],
    mut results: _SmallStack[downcast[H, FoldHandler].Result, val_cap],
    var acc: downcast[H, FoldHandler].Result,
    mut current: Pointer[S, ImmUntrackedOrigin],
    mut current_has_key: Bool,
    mut current_key: Int,
    mut memo: _LazyMemo[downcast[H, FoldHandler].Result, Memo, memoize],
    mut handler: H,
) raises downcast[H, FoldHandler].Error -> Optional[downcast[H, FoldHandler].Result]:
    """Advance the top fixed-arity fold frame, eliding tag dispatch when only one constructor suspends."""
    comptime if _union_suspending_count[S]() == 1:
        comptime only = _union_only_suspending[S]()
        return _resume_fixed_case[S, H, Memo, memoize, only](
            frames, results, acc^, current, current_has_key, current_key, memo, handler
        )
    var ctor = Int(frames.top().ctor)
    comptime for i in range(S.Cases.count):
        comptime if _case_one_arity[S, i]() > 0:
            if ctor == i:
                return _resume_fixed_case[S, H, Memo, memoize, i](
                    frames, results, acc^, current, current_has_key, current_key, memo, handler
                )
    abort("InductiveUnion: invalid suspended frame tag")


def _bottom_up_fold_fixed[
    S: InductiveUnion, H: FoldHandler, Memo: Copyable & Deinitable, memoize: Bool
](
    root: S, mut handler: H
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    """16B/24B fixed-arity fold loop with inline `_SmallStack`, inline right-leaf path, and `acc` register."""
    comptime R = downcast[H, FoldHandler].Result
    comptime val_cap = _small_inline_cap[R, _SMALL_STACK_DEFAULT]()
    var frames = _SmallStack[_FastFoldFrame[S, memoize], _SMALL_STACK_DEFAULT]()
    var results = _SmallStack[R, val_cap]()
    var memo = _LazyMemo[R, Memo, memoize]()
    var current = Pointer(to=root).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
    var current_has_key = False
    var current_key = 0
    while True:
        var acc = _descend_fixed[S, H, Memo, memoize](
            current, current_has_key, current_key, frames, results, memo, handler
        )
        while True:
            if not frames:
                return acc^
            var done = _resume_fixed_step[S, H, Memo, memoize](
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
def _next_child_in_case[S: InductiveUnion, C: AnyType, memoize: Bool](
    ref payload: C,
    mut field: Int,
    mut sub: Int,
    mut out_node: Pointer[S, ImmUntrackedOrigin],
    mut out_has_key: Bool,
    mut out_key: Int,
) -> Bool:
    """Advance `(field, sub)` to the next structural child of `payload`."""
    comptime fields = reflect[C].field_types()
    comptime count = reflect[C].field_count()
    comptime for f in range(count):
        comptime shape = _shape_of[S.Child, fields[f]]()
        comptime if shape == _ONE:
            if field <= f:
                field = f + 1
                sub = 0
                _record_child[S, memoize](
                    rebind[S.Child](reflect[C].field_ref[f](payload)), out_node, out_has_key, out_key
                )
                return True
        elif shape == _MANY:
            if field <= f:
                ref items = rebind[List[S.Child]](reflect[C].field_ref[f](payload))
                if field < f:
                    field = f
                    sub = 0
                if sub < len(items):
                    _record_child[S, memoize](items.unsafe_get(sub), out_node, out_has_key, out_key)
                    sub += 1
                    return True
                field = f + 1
                sub = 0
        elif shape == _MAYBE:
            if field <= f:
                field = f + 1
                sub = 0
                ref maybe = rebind[Optional[S.Child]](reflect[C].field_ref[f](payload))
                if maybe:
                    _record_child[S, memoize](maybe.unsafe_value(), out_node, out_has_key, out_key)
                    return True
    field = count
    sub = 0
    return False


@always_inline
def _resume_step[S: InductiveUnion, H: FoldHandler, memoize: Bool, val_cap: Int](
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
        comptime if _has_child_fields[S.Child, S.Cases.Case[i]]():
            if ctor == i:
                ref payload = top.node[].get[i]()
                if _next_child_in_case[S, S.Cases.Case[i], memoize](
                    payload, field, sub, out_node, out_has_key, out_key
                ):
                    top.field = UInt16(field)
                    top.sub = UInt32(sub)
                    return None
                return Optional(handler.fold(payload, results.span_from(top.base)))
    abort("InductiveUnion: invalid suspended frame tag")


def _bottom_up_fold_impl[
    S: InductiveUnion, H: FoldHandler, Memo: Copyable & Deinitable, memoize: Bool
](
    root: S, mut handler: H
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    """Canonical flat-frame bottom-up fold loop: fixed-arity fast path or general cursor loop."""
    comptime if _is_fixed_arity_union[S]():
        return _bottom_up_fold_fixed[S, H, Memo, memoize](root, handler)
    comptime R = downcast[H, FoldHandler].Result
    comptime val_cap = _small_inline_cap[R, _SMALL_STACK_DEFAULT]()
    var frames = _SmallStack[_FoldFrame[S, memoize], _SMALL_STACK_DEFAULT]()
    var results = _SmallStack[R, val_cap]()
    var memo = _LazyMemo[R, Memo, memoize]()
    var current = Pointer(to=root).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
    var current_has_key = False
    var current_key = 0
    var next_node = current
    var next_has_key = False
    var next_key = 0
    while True:
        # Descend until a memo hit, `enter` prune, or leaf completes in a single constructor dispatch.
        while True:
            comptime if memoize:
                if current_has_key:
                    var cached = memo.lookup(current_key)
                    if cached:
                        results.push(cached.take())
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
                                memo.store(current_key, res)
                        results.push(res^)
                    else:
                        comptime if not _has_child_fields[S.Child, S.Cases.Case[i]]():
                            var res = handler.fold(payload, results.empty_span())
                            comptime if memoize:
                                if current_has_key:
                                    memo.store(current_key, res)
                            results.push(res^)
                        else:
                            var field = 0
                            var sub = 0
                            if _next_child_in_case[S, S.Cases.Case[i], memoize](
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
                                        memo.store(current_key, res)
                                results.push(res^)
                    break
            if not matched:
                abort("InductiveUnion: invalid case tag")
            if not pushed:
                break
        # Resume non-leaf ancestors until one demands another child or the root completes.
        while True:
            if not frames:
                return results.pop()
            ref top = frames.top()
            var maybe_res = _resume_step[S, H, memoize](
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
                    memo.store(rebind[Int](top.memo_key), res)
            var base = top.base
            frames.drop()
            results.shrink(base)
            results.push(res^)


@always_inline
def _fold_unmemoized[S: InductiveUnion, H: FoldHandler, caller: String](
    root: S, mut handler: H
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    comptime admitted = S.Child.Target == S
    comptime assert admitted, caller + ": InductiveUnion.Child.Target must equal Self"
    comptime if admitted:
        return _bottom_up_fold_impl[S, H, _NoMemo, False](root, handler)
    else:
        abort(caller + ": InductiveUnion.Child.Target must equal Self")


@always_inline
def _fold_memoized[S: InductiveUnion, H: FoldHandler, caller: String](
    root: S, mut handler: H
) raises downcast[H, FoldHandler].Error -> downcast[H, FoldHandler].Result:
    comptime target_ok = S.Child.Target == S
    comptime assert target_ok, caller + ": InductiveUnion.Child.Target must equal Self"
    comptime ident_ok = conforms_to(S.Child, Identifiable)
    comptime assert ident_ok, caller + ": InductiveUnion.Child must conform to Identifiable"
    comptime copy_ok = conforms_to(downcast[H, FoldHandler].Result, Copyable)
    comptime assert copy_ok, caller + ": FoldHandler.Result must be Copyable"
    comptime if target_ok and ident_ok and copy_ok:
        comptime Memo = downcast[downcast[H, FoldHandler].Result, Copyable & Deinitable]
        return _bottom_up_fold_impl[S, H, Memo, True](root, handler)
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
    `List`/`Optional` children) with zero reference-count traffic.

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

    Uses the same borrowed inline-stack traversal as `bottom_up_fold` (24-byte
    fixed-arity or 32-byte general frames), caching results for shared
    `S.Child` handles (`shared()` is true) under `identity()` for the duration
    of this invocation. Works for both heap-root handles (`Node`) and
    stack-rooted inline sums whose children use `Indirect[Self]`. Requires
    `S.Child` to conform to `Identifiable` and `H.Result` to conform to
    `Copyable`.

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


# ----------------------------------------------------------------- structural equality

def _all_non_child_fields_equatable[S: InductiveUnion]() -> Bool:
    """Whether every non-child field across all constructors of `S` conforms to `Equatable`."""
    comptime for i in range(S.Cases.count):
        comptime C = S.Cases.Case[i]
        comptime Fs = reflect[C].field_types()
        comptime for f in range(reflect[C].field_count()):
            comptime if _shape_of[S.Child, Fs[f]]() == _FIELD:
                comptime if not conforms_to(Fs[f], Equatable):
                    return False
    return True


@always_inline
def _push_child_pair[S: InductiveUnion, cap: Int](
    ref ca: S.Child,
    ref cb: S.Child,
    mut pending: _SmallStack[Tuple[Pointer[S, ImmUntrackedOrigin], Pointer[S, ImmUntrackedOrigin]], cap],
):
    comptime if conforms_to(S.Child, Identifiable):
        if rebind[downcast[S.Child, Identifiable]](ca).identity() == rebind[downcast[S.Child, Identifiable]](cb).identity():
            return
    pending.push((_deref_ptr[S](ca), _deref_ptr[S](cb)))


@always_inline
def _compare_case[S: InductiveUnion, C: AnyType, cap: Int](
    ref a: C,
    ref b: C,
    mut pending: _SmallStack[Tuple[Pointer[S, ImmUntrackedOrigin], Pointer[S, ImmUntrackedOrigin]], cap],
) -> Bool:
    """Compare non-child fields of `C` and enqueue child pairs (short-circuiting identical handles)."""
    comptime Fs = reflect[C].field_types()
    comptime for f in range(reflect[C].field_count()):
        comptime shape = _shape_of[S.Child, Fs[f]]()
        comptime if shape == _FIELD:
            comptime Eq = downcast[Fs[f], Equatable]
            if rebind[Eq](reflect[C].field_ref[f](a)) != rebind[Eq](reflect[C].field_ref[f](b)):
                return False
        elif shape == _ONE:
            _push_child_pair[S](
                rebind[S.Child](reflect[C].field_ref[f](a)),
                rebind[S.Child](reflect[C].field_ref[f](b)),
                pending,
            )
        elif shape == _MANY:
            ref la = rebind[List[S.Child]](reflect[C].field_ref[f](a))
            ref lb = rebind[List[S.Child]](reflect[C].field_ref[f](b))
            if len(la) != len(lb):
                return False
            for k in range(len(la)):
                _push_child_pair[S](la.unsafe_get(k), lb.unsafe_get(k), pending)
        elif shape == _MAYBE:
            ref ma = rebind[Optional[S.Child]](reflect[C].field_ref[f](a))
            ref mb = rebind[Optional[S.Child]](reflect[C].field_ref[f](b))
            if Bool(ma) != Bool(mb):
                return False
            if ma:
                _push_child_pair[S](ma.unsafe_value(), mb.unsafe_value(), pending)
    return True


def structural_eq[S: InductiveUnion](a: S, b: S) -> Bool:
    """Compare two `InductiveUnion` values structurally in constant native stack space.

    Compares active constructor tags and all non-child fields (`Equatable`)
    iteratively using borrowed pointers and an inline small-buffer stack with
    zero reference-count traffic. When `S` or `S.Child` conforms to
    `Identifiable`, equal identities short-circuit immediately without
    descending into shared sub-DAGs (assuming reflexive `Equatable` non-child
    fields).

    Parameters:
        S: An `InductiveUnion` (`S.Child.Target == S`) whose non-child fields conform to `Equatable`.

    Args:
        a: The first value, borrowed.
        b: The second value, borrowed.

    Returns:
        True when `a` and `b` are structurally equal.
    """
    comptime target_ok = S.Child.Target == S
    comptime assert target_ok, "structural_eq: InductiveUnion.Child.Target must equal Self"
    comptime eq_ok = _all_non_child_fields_equatable[S]()
    comptime assert eq_ok, "structural_eq: every non-child constructor field must conform to Equatable"
    comptime if target_ok and eq_ok:
        comptime if conforms_to(S, Identifiable):
            if rebind[downcast[S, Identifiable]](a).identity() == rebind[downcast[S, Identifiable]](b).identity():
                return True
        var pa0 = Pointer(to=a).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
        var pb0 = Pointer(to=b).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
        if pa0 == pb0:
            return True
        var pending = _SmallStack[
            Tuple[Pointer[S, ImmUntrackedOrigin], Pointer[S, ImmUntrackedOrigin]], _SMALL_STACK_DEFAULT
        ]()
        pending.push((pa0, pb0))
        while pending:
            var pair = pending.pop()
            var pa = pair[0]
            var pb = pair[1]
            if pa == pb:
                continue
            var tag_a = pa[].tag()
            if tag_a != pb[].tag():
                return False
            var matched = False
            comptime for i in range(S.Cases.count):
                if tag_a == i:
                    matched = True
                    if not _compare_case[S](pa[].get[i](), pb[].get[i](), pending):
                        return False
                    break
            if not matched:
                abort("InductiveUnion: invalid case tag")
        return True
    else:
        abort("structural_eq: requirements not satisfied")
