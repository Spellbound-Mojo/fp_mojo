"""Unique-ownership iterative algorithms (`mut_visit`, `mut_rewrite`, `consume_fold`) over `Owned` and `OwnedNode` trees.

These algorithms exploit unique ownership (no aliasing, no reference counting)
to mutate uniquely-owned `MutInductiveUnion` trees in place with zero
reallocation and to consume `ConsumableInductive` trees bottom-up while moving
non-copyable payloads and results out by value—all in constant native stack
space with typed error propagation.
"""
from std.builtin.rebind import downcast, rebind_var
from std.os import abort
from fp.adt.protocols import (
    ConsumableInductive,
    MutChildHandle,
    MutInductiveUnion,
    OwnedChildHandle,
    Value,
)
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
from fp.adt._stack import _SMALL_STACK_DEFAULT, _SmallStack, _small_inline_cap


trait MutVisitor:
    """Receives each active constructor of a uniquely-owned `MutInductiveUnion` by mutable reference.

    Override `should_descend` to prune subtrees after visiting a node, or
    `should_stop` to halt traversal immediately. `Error` defaults to `Never`.
    """

    comptime Error: Value = Never
    """The error type raised by `visit` and `should_descend`; `Never` when infallible."""

    def visit[C: Value](mut self, mut payload: C) raises Self.Error:
        """Inspect or mutate one active constructor in place.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: A mutable reference to the active constructor.

        Raises:
            `Error` on failure, stopping traversal immediately.
        """
        ...

    @always_inline
    def should_descend[C: Value](mut self, ref payload: C) raises Self.Error -> Bool:
        """Decide whether to descend into the structural children of `payload`.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: An immutable reference to the active constructor.

        Returns:
            True to descend into structural children, False to prune.

        Raises:
            `Error` on failure.
        """
        return True

    @always_inline
    def should_stop(self) -> Bool:
        """Return True to halt traversal immediately after `visit` returns.

        Returns:
            True to stop traversal immediately, False to continue.
        """
        return False


trait MutRewriteHandler:
    """Bottom-up in-place rewriter for uniquely-owned `MutInductiveUnion` trees.

    Children are rewritten before their parent. `rewrite` receives the active
    constructor by mutable reference: mutate fields in place and return `None`
    for zero-allocation updates, or return `Optional(replacement^)` to replace
    the entire node in place.
    """

    comptime Target: Value
    """The inductive tree type being rewritten (must equal `S`)."""
    comptime Error: Value = Never
    """The error type raised by `should_descend` and `rewrite`; `Never` when infallible."""

    @always_inline
    def should_descend[C: Value](mut self, ref payload: C) raises Self.Error -> Bool:
        """Optional pre-order hook deciding whether to rewrite a constructor's children first.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: An immutable reference to the active constructor.

        Returns:
            True to rewrite children before calling `rewrite` on this node, False to skip children.

        Raises:
            `Error` on failure.
        """
        return True

    def rewrite[C: Value](mut self, mut payload: C) raises Self.Error -> Optional[Self.Target]:
        """Mutate `payload` in place (returning `None`) or return a replacement node.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: A mutable reference to the active constructor (children already rewritten).

        Returns:
            `None` to keep this node (with any in-place edits), or `Optional(replacement^)` to replace it.

        Raises:
            `Error` on failure.
        """
        ...


trait ConsumeFoldHandler:
    """Consuming bottom-up fold algebra moving non-copyable payloads and child results out by value.

    Used with `consume_fold` and `consume_fold_mut` on uniquely-owned
    `ConsumableInductive` trees (`OwnedNode[F]` or custom `Owned[Self]` sums).
    Because structural child handles are detached and consumed before `fold`
    runs, `fold` should consume non-child payload fields from `payload` and
    take already-folded child values from `children` (never dereferencing the
    detached child slots of `payload`).
    """

    comptime Result: Value
    """The folded result type (need not be `Copyable`)."""
    comptime Error: Value = Never
    """The error type raised by `enter` and `fold`; `Never` when infallible."""

    @always_inline
    def enter[C: Value](mut self, ref payload: C) raises Self.Error -> Optional[Self.Result]:
        """Optional pre-order pruning hook called before detaching children.

        Return `Optional(result^)` to short-circuit this subtree (destroying it
        iteratively) without descending or calling `fold`, or `None` to descend.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: An immutable reference to the active constructor.

        Returns:
            An immediate result to prune this subtree, or `None` to descend.

        Raises:
            `Error` on failure.
        """
        return None

    def fold[C: Value](
        mut self, var payload: C, var children: List[Self.Result]
    ) raises Self.Error -> Self.Result:
        """Consume `payload` and its folded `children` to produce a result.

        Parameters:
            C: The active constructor's concrete type.

        Args:
            payload: The active constructor, moved in by value (non-child fields intact; child handles already consumed).
            children: Owned `List` of folded child results in declaration order.

        Returns:
            The folded result for this node.

        Raises:
            `Error` on failure.
        """
        ...


# ----------------------------------------------------------------- in-place mut_visit

@always_inline
def _deref_mut_ptr[S: MutInductiveUnion](mut child: S.Child) -> Pointer[S, MutUntrackedOrigin]:
    return Pointer(to=rebind[S](rebind[downcast[S.Child, MutChildHandle]](child).deref_mut())).unsafe_origin_cast[
        MutUntrackedOrigin
    ]()


@always_inline
def _push_mut_slot[S: MutInductiveUnion, T: AnyType, cap: Int](
    mut slot: T, mut pending: _SmallStack[Pointer[S, MutUntrackedOrigin], cap]
):
    comptime shape = _shape_of[S.Child, T]()
    comptime if shape == _ONE:
        pending.push(_deref_mut_ptr[S](rebind[S.Child](slot)))
    elif shape == _MANY:
        ref items = rebind[List[S.Child]](slot)
        var idx = len(items)
        while idx > 0:
            idx -= 1
            pending.push(_deref_mut_ptr[S](items[idx]))
    elif shape == _MAYBE:
        ref maybe = rebind[Optional[S.Child]](slot)
        if maybe:
            pending.push(_deref_mut_ptr[S](maybe.unsafe_value()))
    elif shape == _FIXED:
        comptime N = _array_len[S.Child, T]()
        ref fixed = rebind[Array[S.Child, N]](slot)
        var idx = N
        while idx > 0:
            idx -= 1
            pending.push(_deref_mut_ptr[S](fixed[idx]))


@always_inline
def _push_mut_children_reversed[S: MutInductiveUnion, C: AnyType, cap: Int](
    mut payload: C, mut pending: _SmallStack[Pointer[S, MutUntrackedOrigin], cap]
):
    comptime if _shape_of[S.Child, C]() != _FIELD:
        _push_mut_slot[S, C](payload, pending)
        return
    comptime if reflect[C].is_struct() and not _is_std_opaque[C]():
        comptime fields = reflect[C].field_types()
        comptime count = reflect[C].field_count()
        comptime for fr in range(count):
            comptime f = count - 1 - fr
            _push_mut_slot[S, fields[f]](reflect[C].field_ref[f](payload), pending)


def mut_visit[S: MutInductiveUnion, V: MutVisitor](
    mut root: S, mut visitor: V
) raises downcast[V, MutVisitor].Error:
    """Visit and mutate a uniquely-owned `MutInductiveUnion` tree in pre-order in constant stack space.

    Traverses `root` iteratively through `MutChildHandle.deref_mut` and
    `MutInductiveUnion.get_mut` with zero heap allocation for depth <= 64.

    Parameters:
        S: A `MutInductiveUnion` whose `Child` conforms to `MutChildHandle` and targets `S`.
        V: The `MutVisitor` implementation.

    Args:
        root: The root value, borrowed mutably.
        visitor: The mutable visitor receiving each active constructor in pre-order.

    Raises:
        `V.Error` if `visitor.visit` or `visitor.should_descend` raises.
    """
    comptime admitted = _admit_inductive[S, "mut_visit"]()
    comptime mut_ok = conforms_to(S.Child, MutChildHandle)
    comptime assert mut_ok, "mut_visit: InductiveUnion.Child must conform to MutChildHandle"
    comptime if admitted and mut_ok:
        var pending = _SmallStack[Pointer[S, MutUntrackedOrigin], _SMALL_STACK_DEFAULT]()
        pending.push(Pointer(to=root).unsafe_origin_cast[MutUntrackedOrigin]())
        while pending:
            var node = pending.pop()
            var tag = node[].tag()
            var matched = False
            comptime for i in range(S.Cases.count):
                if tag == i:
                    matched = True
                    ref payload = node[].get_mut[i]()
                    visitor.visit(payload)
                    if visitor.should_stop():
                        return
                    comptime if _has_case_children[S.Child, S.Cases.Case[i]]():
                        if visitor.should_descend(payload):
                            _push_mut_children_reversed[S, S.Cases.Case[i]](payload, pending)
                    break
            if not matched:
                abort("MutInductiveUnion: invalid case tag")


# ----------------------------------------------------------------- in-place bottom-up mut_rewrite

struct _MutRewriteFrame[S: MutInductiveUnion](Movable):
    var node: Pointer[Self.S, MutUntrackedOrigin]
    var sub: UInt32
    var ctor: UInt16
    var field: UInt16

    @always_inline
    def __init__(out self, node: Pointer[Self.S, MutUntrackedOrigin], ctor: Int, field: Int, sub: Int):
        self.node = node
        self.sub = UInt32(sub)
        self.ctor = UInt16(ctor)
        self.field = UInt16(field)


@always_inline
def _next_mut_slot[S: MutInductiveUnion, T: AnyType, f: Int](
    mut slot: T,
    mut field: Int,
    mut sub: Int,
    mut out_node: Pointer[S, MutUntrackedOrigin],
) -> Bool:
    comptime shape = _shape_of[S.Child, T]()
    comptime if shape == _ONE:
        if field <= f:
            field = f + 1
            sub = 0
            out_node = _deref_mut_ptr[S](rebind[S.Child](slot))
            return True
    elif shape == _MANY:
        if field <= f:
            ref items = rebind[List[S.Child]](slot)
            if field < f:
                field = f
                sub = 0
            if sub < len(items):
                out_node = _deref_mut_ptr[S](items[sub])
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
                out_node = _deref_mut_ptr[S](maybe.unsafe_value())
                return True
    elif shape == _FIXED:
        if field <= f:
            comptime N = _array_len[S.Child, T]()
            ref fixed = rebind[Array[S.Child, N]](slot)
            if field < f:
                field = f
                sub = 0
            if sub < N:
                out_node = _deref_mut_ptr[S](fixed[sub])
                sub += 1
                return True
            field = f + 1
            sub = 0
    return False


@always_inline
def _next_mut_child_in_case[S: MutInductiveUnion, C: AnyType](
    mut payload: C,
    mut field: Int,
    mut sub: Int,
    mut out_node: Pointer[S, MutUntrackedOrigin],
) -> Bool:
    comptime if _shape_of[S.Child, C]() != _FIELD:
        return _next_mut_slot[S, C, 0](payload, field, sub, out_node)
    comptime if reflect[C].is_struct() and not _is_std_opaque[C]():
        comptime fields = reflect[C].field_types()
        comptime count = reflect[C].field_count()
        comptime for f in range(count):
            if _next_mut_slot[S, fields[f], f](reflect[C].field_ref[f](payload), field, sub, out_node):
                return True
        field = count
        sub = 0
    return False


def mut_rewrite[S: MutInductiveUnion, H: MutRewriteHandler](
    mut root: S, mut handler: H
) raises downcast[H, MutRewriteHandler].Error:
    """Rewrite a uniquely-owned `MutInductiveUnion` tree bottom-up in place in constant stack space.

    For each node, children are rewritten first (unless `handler.should_descend`
    returns `False`), then `handler.rewrite` mutates the node in place (returning
    `None`, zero allocation) or returns `Optional(replacement^)` to replace the
    node in place.

    Parameters:
        S: A `MutInductiveUnion` whose `Child` conforms to `MutChildHandle` and targets `S`.
        H: A `MutRewriteHandler` whose `Target` equals `S`.

    Args:
        root: The root value, rewritten in place.
        handler: The bottom-up mutable rewrite handler.

    Raises:
        `H.Error` if `handler.should_descend` or `handler.rewrite` raises.
    """
    comptime admitted = _admit_inductive[S, "mut_rewrite"]()
    comptime mut_ok = conforms_to(S.Child, MutChildHandle)
    comptime assert mut_ok, "mut_rewrite: InductiveUnion.Child must conform to MutChildHandle"
    comptime target_ok = downcast[H, MutRewriteHandler].Target == S
    comptime assert target_ok, "mut_rewrite: MutRewriteHandler.Target must equal S"
    comptime if admitted and mut_ok and target_ok:
        var frames = _SmallStack[_MutRewriteFrame[S], _SMALL_STACK_DEFAULT]()
        var current = Pointer(to=root).unsafe_origin_cast[MutUntrackedOrigin]()
        var next_node = current
        while True:
            while True:
                var ctor = current[].tag()
                var pushed = False
                var matched = False
                comptime for i in range(S.Cases.count):
                    if ctor == i:
                        matched = True
                        ref payload = current[].get_mut[i]()
                        comptime if _has_case_children[S.Child, S.Cases.Case[i]]():
                            if handler.should_descend(payload):
                                var field = 0
                                var sub = 0
                                if _next_mut_child_in_case[S, S.Cases.Case[i]](payload, field, sub, next_node):
                                    frames.push(_MutRewriteFrame[S](current, ctor, field, sub))
                                    current = next_node
                                    pushed = True
                        if not pushed:
                            var repl = handler.rewrite(payload)
                            if repl:
                                current[] = rebind_var[S](repl.take())
                        break
                if not matched:
                    abort("MutInductiveUnion: invalid case tag")
                if not pushed:
                    break
            while True:
                if not frames:
                    return
                ref top = frames.top()
                var ctor = Int(top.ctor)
                var field = Int(top.field)
                var sub = Int(top.sub)
                var descended = False
                var matched = False
                comptime for i in range(S.Cases.count):
                    comptime if _has_case_children[S.Child, S.Cases.Case[i]]():
                        if ctor == i:
                            matched = True
                            ref payload = top.node[].get_mut[i]()
                            if _next_mut_child_in_case[S, S.Cases.Case[i]](payload, field, sub, next_node):
                                top.field = UInt16(field)
                                top.sub = UInt32(sub)
                                current = next_node
                                descended = True
                            else:
                                var node = top.node
                                frames.drop()
                                var repl = handler.rewrite(node[].get_mut[i]())
                                if repl:
                                    node[] = rebind_var[S](repl.take())
                            break
                if not matched:
                    abort("MutInductiveUnion: invalid suspended frame tag")
                if descended:
                    break


# ----------------------------------------------------------------- consuming bottom-up fold

struct _ConsumeFrame[S: ConsumableInductive & MutInductiveUnion](Movable):
    var node: Self.S
    var base: Int
    var sub: UInt32
    var ctor: UInt16
    var field: UInt16

    @always_inline
    def __init__(out self, var node: Self.S, ctor: Int, field: Int, sub: Int, base: Int):
        self.node = node^
        self.base = base
        self.sub = UInt32(sub)
        self.ctor = UInt16(ctor)
        self.field = UInt16(field)

    @always_inline
    def into_node(deinit self) -> Self.S:
        return self.node^


@always_inline
def _detach_child_slot[S: ConsumableInductive & MutInductiveUnion, T: AnyType, f: Int](
    mut slot: T,
    mut field: Int,
    mut sub: Int,
) -> Optional[S]:
    comptime shape = _shape_of[S.Child, T]()
    comptime if shape == _ONE:
        if field <= f:
            field = f + 1
            sub = 0
            ref ch = rebind[downcast[S.Child, OwnedChildHandle]](slot)
            return Optional(rebind_var[S](ch._detach_target()))
    elif shape == _MANY:
        if field <= f:
            ref items = rebind[List[S.Child]](slot)
            if field < f:
                field = f
                sub = 0
            if sub < len(items):
                var idx = sub
                sub += 1
                ref ch = rebind[downcast[S.Child, OwnedChildHandle]](items[idx])
                return Optional(rebind_var[S](ch._detach_target()))
            field = f + 1
            sub = 0
    elif shape == _MAYBE:
        if field <= f:
            field = f + 1
            sub = 0
            ref maybe = rebind[Optional[S.Child]](slot)
            if maybe:
                var owned_child = maybe.take()
                return Optional(
                    rebind_var[S](rebind_var[downcast[S.Child, OwnedChildHandle]](owned_child^).take_target())
                )
    elif shape == _FIXED:
        if field <= f:
            comptime N = _array_len[S.Child, T]()
            ref fixed = rebind[Array[S.Child, N]](slot)
            if field < f:
                field = f
                sub = 0
            if sub < N:
                var idx = sub
                sub += 1
                ref ch = rebind[downcast[S.Child, OwnedChildHandle]](fixed[idx])
                return Optional(rebind_var[S](ch._detach_target()))
            field = f + 1
            sub = 0
    return None


@always_inline
def _detach_next_child_in_case[S: ConsumableInductive & MutInductiveUnion, C: AnyType](
    mut payload: C,
    mut field: Int,
    mut sub: Int,
) -> Optional[S]:
    """Detach and move out the next structural child of `payload`, leaving its slot inert."""
    comptime if _shape_of[S.Child, C]() != _FIELD:
        return _detach_child_slot[S, C, 0](payload, field, sub)
    comptime if reflect[C].is_struct() and not _is_std_opaque[C]():
        comptime fields = reflect[C].field_types()
        comptime count = reflect[C].field_count()
        comptime for f in range(count):
            var detached = _detach_child_slot[S, fields[f], f](reflect[C].field_ref[f](payload), field, sub)
            if detached:
                return detached^
        field = count
        sub = 0
    return None


@always_inline
def _pop_child_results[R: Value, val_cap: Int](mut results: _SmallStack[R, val_cap], base: Int) -> List[R]:
    var count = len(results) - base
    if count == 0:
        return List[R]()
    var kids = List[R](capacity=count)
    for _ in range(count):
        kids.append(results.pop())
    kids.reverse()
    return kids^


def _consume_fold_impl[S: ConsumableInductive & MutInductiveUnion, H: ConsumeFoldHandler, caller: String](
    var root: S, mut handler: H
) raises downcast[H, ConsumeFoldHandler].Error -> downcast[H, ConsumeFoldHandler].Result:
    comptime admitted = _admit_inductive[S, caller]()
    comptime owned_ok = conforms_to(S.Child, OwnedChildHandle)
    comptime assert owned_ok, caller + ": InductiveUnion.Child must conform to OwnedChildHandle"
    comptime if admitted and owned_ok:
        comptime R = downcast[H, ConsumeFoldHandler].Result
        comptime frame_cap = _small_inline_cap[_ConsumeFrame[S], _SMALL_STACK_DEFAULT]()
        comptime val_cap = _small_inline_cap[R, _SMALL_STACK_DEFAULT]()
        var frames = _SmallStack[_ConsumeFrame[S], frame_cap]()
        var results = _SmallStack[R, val_cap]()
        var current = Optional[S](root^)
        while True:
            while True:
                var node = current.take()
                var ctor = node.tag()
                var base = len(results)
                var pushed = False
                var matched = False
                comptime for i in range(S.Cases.count):
                    if ctor == i:
                        matched = True
                        var early = handler.enter(node.get[i]())
                        if early:
                            results.push(early.take())
                        else:
                            comptime if not _has_case_children[S.Child, S.Cases.Case[i]]():
                                var payload = node^.take_case[i]()
                                results.push(handler.fold(payload^, List[R]()))
                            else:
                                var field = 0
                                var sub = 0
                                var first_child = _detach_next_child_in_case[S, S.Cases.Case[i]](
                                    node.get_mut[i](), field, sub
                                )
                                if first_child:
                                    frames.push(_ConsumeFrame[S](node^, ctor, field, sub, base))
                                    current = first_child^
                                    pushed = True
                                else:
                                    var payload = node^.take_case[i]()
                                    results.push(handler.fold(payload^, List[R]()))
                        break
                if not matched:
                    abort("ConsumableInductive: invalid case tag")
                if not pushed:
                    break
            while True:
                if not frames:
                    return results.pop()
                ref top = frames.top()
                var ctor = Int(top.ctor)
                var field = Int(top.field)
                var sub = Int(top.sub)
                var descended = False
                var matched = False
                comptime for i in range(S.Cases.count):
                    comptime if _has_case_children[S.Child, S.Cases.Case[i]]():
                        if ctor == i:
                            matched = True
                            var next_child = _detach_next_child_in_case[S, S.Cases.Case[i]](
                                top.node.get_mut[i](), field, sub
                            )
                            if next_child:
                                top.field = UInt16(field)
                                top.sub = UInt32(sub)
                                current = next_child^
                                descended = True
                            else:
                                var frame = frames.pop()
                                var kids = _pop_child_results(results, frame.base)
                                var payload = frame^.into_node().take_case[i]()
                                results.push(handler.fold(payload^, kids^))
                            break
                if not matched:
                    abort("ConsumableInductive: invalid suspended frame tag")
                if descended:
                    break
    else:
        abort(caller + ": requirements not satisfied")


def consume_fold[S: ConsumableInductive & MutInductiveUnion, H: ConsumeFoldHandler & Deinitable](
    var root: S, var handler: H
) raises downcast[H, ConsumeFoldHandler].Error -> downcast[H, ConsumeFoldHandler].Result:
    """Consume `root` bottom-up, moving non-copyable payloads and child results into `handler`.

    Operates iteratively in constant native stack space over uniquely-owned
    `OwnedNode[F]` or custom `Owned[Self]` trees. On an error raised mid-fold,
    all unvisited subtrees and partial results unwind cleanly without leaks.

    Parameters:
        S: A uniquely-owned `ConsumableInductive & MutInductiveUnion` whose `Child` conforms to `OwnedChildHandle`.
        H: The `ConsumeFoldHandler` implementation.

    Args:
        root: The root value, consumed.
        handler: The consuming fold algebra, moved in.

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `handler.enter` or `handler.fold` raises.
    """
    return _consume_fold_impl[S, H, "consume_fold"](root^, handler)


def consume_fold_mut[S: ConsumableInductive & MutInductiveUnion, H: ConsumeFoldHandler](
    var root: S, mut handler: H
) raises downcast[H, ConsumeFoldHandler].Error -> downcast[H, ConsumeFoldHandler].Result:
    """Consume `root` bottom-up with a mutable `handler` whose state survives the fold.

    Parameters:
        S: A uniquely-owned `ConsumableInductive & MutInductiveUnion` whose `Child` conforms to `OwnedChildHandle`.
        H: The `ConsumeFoldHandler` implementation.

    Args:
        root: The root value, consumed.
        handler: The consuming fold algebra, borrowed mutably.

    Returns:
        The folded result of `root`.

    Raises:
        `H.Error` if `handler.enter` or `handler.fold` raises.
    """
    return _consume_fold_impl[S, H, "consume_fold_mut"](root^, handler)
