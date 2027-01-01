"""Generalized Tier 2 matching over any `LayeredInductive` and consuming `rewrite` over `OwnedNode[F]`.

Shares clause sets, compile-time match planning, argument construction,
admission checks, and exact error forwarding with `fp.matching._engine`,
extending recursive folded matching beyond `Node[F]` to any `LayeredInductive`
(including `OwnedNode[F]` and custom `Owned`/`Indirect` layered sums) and
providing zero-copy consuming bottom-up `fp.rewrite` for uniquely-owned
`OwnedNode[F]` trees.
"""
from std.builtin.rebind import downcast, rebind_var
from std.os import abort
from fp.adt.protocols import Identifiable, LayeredInductive, Data, Value, _StrictTreeHint
from fp.adt.data import OwnedNode, _OwnedNodeFrame, _admit_data, _detach_owned_node_child
from fp.adt.reclaim import (
    _FIXED,
    _MANY,
    _MAYBE,
    _ONE,
    _admit_inductive,
    _array_len,
    _shape_of,
)
from fp.adt._memo import _LazyMemo, _NoMemo
from fp.adt._stack import _SMALL_STACK_DEFAULT, _SmallStack, _small_inline_cap
from fp.matching.clauses import _Declinable, _MoveDeclinable
from fp.matching._engine import (
    _ClauseSet,
    _admit_plan,
    _argument,
    _call_owned,
    _can_suspend,
    _candidate,
    _candidates,
    _guarded,
    _invoke,
    _name,
    _new_at,
    _raw_single_plan,
    _step_after,
    _takes,
)
from fp._internal.errors import _ErrorCompatible


# ----------------------------------------------------------------- LayeredInductive match admission

def _layered_cases_match[S: LayeredInductive]() -> Bool:
    comptime Expected = S.Of.Layer[S.Child]
    comptime if S.Cases.count != Expected.count:
        return False
    comptime for i in range(S.Cases.count):
        comptime if S.Cases.Case[i] != Expected.Case[i]:
            return False
    return True


def _raw_single_layered[S: LayeredInductive, C: _ClauseSet, R: Value]() -> Bool:
    """Whether a `LayeredInductive` match evaluates no recursive fields and can run inline."""
    return _raw_single_plan[S, C, R]()


def _admit_layered[S: LayeredInductive, C: _ClauseSet, R: Value, E: Value, X: AnyType]() -> Bool:
    """Compile-time admission rules for recursive `fp.match` over any `LayeredInductive`."""
    comptime assert _admit_inductive[S, "fp.match"]()
    comptime assert _layered_cases_match[S](), (
        "fp.match: LayeredInductive.Cases must equal Of.Layer[Child]"
    )
    return _admit_plan[S, C, R, E, X, False, False]()


# ----------------------------------------------------------------- LayeredInductive iterative engine

struct _LayeredFrame[S: LayeredInductive](Movable):
    var node: Pointer[Self.S, ImmUntrackedOrigin]
    var base: Int
    var sub: Int
    var memo_key: Int
    var pc: Int32
    var ctor: UInt16
    var has_memo: Bool

    @always_inline
    def __init__(out self, node: Pointer[Self.S, ImmUntrackedOrigin], has_memo: Bool, memo_key: Int):
        self.node = node
        self.base = 0
        self.sub = 0
        self.memo_key = memo_key
        self.pc = 0
        self.ctor = 0
        self.has_memo = has_memo


@always_inline
def _layered_deref[S: LayeredInductive](ref child: S.Child) -> Pointer[S, ImmUntrackedOrigin]:
    return Pointer(to=rebind[S](child.deref())).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()


@always_inline
def _layered_record_child[S: LayeredInductive, memoize: Bool](
    ref child: S.Child,
    mut out_node: Pointer[S, ImmUntrackedOrigin],
    mut out_has_key: Bool,
    mut out_key: Int,
):
    out_node = _layered_deref[S](child)
    comptime if memoize:
        ref ident = rebind[downcast[S.Child, Identifiable]](child)
        out_has_key = ident.shared()
        out_key = ident.identity() if out_has_key else 0
    else:
        out_has_key = False
        out_key = 0


comptime _L_CHILD = 1
comptime _L_DONE = 2


@always_inline
def _layered_call_candidate[
    S: LayeredInductive, C: _ClauseSet, R: Value, E: Value, X: AnyType, i: Int, t: Int, j: Int, val_cap: Int
](
    frame: _LayeredFrame[S],
    mut values: _SmallStack[R, val_cap],
    clauses: C,
    context: X,
) raises E -> C.Sig[j].Out:
    comptime Stored = S.Cases.Case[i]
    comptime A = C.Sig[j].First
    comptime keep = _guarded[C, j]()
    ref stored = frame.node[].get[i]()
    comptime if A == S:
        comptime if not keep:
            values.shrink(frame.base)
        return _invoke[C, j, E](clauses, rebind[A](frame.node[]), context)
    elif A == Stored and not _takes[S, C, R, False, i, t]():
        comptime if not keep:
            values.shrink(frame.base)
        return _invoke[C, j, E](clauses, rebind[A](stored), context)
    else:
        var argument = _argument[S, C, R, False, i, t, A, keep](stored, values, frame.base)
        return _invoke[C, j, E](clauses, rebind[A](argument), context)


@always_inline
def _layered_steps[
    S: LayeredInductive, C: _ClauseSet, R: Value, E: Value, X: AnyType, memoize: Bool, i: Int, val_cap: Int
](
    mut frame: _LayeredFrame[S],
    mut values: _SmallStack[R, val_cap],
    clauses: C,
    context: X,
    mut child: Pointer[S, ImmUntrackedOrigin],
    mut child_has_key: Bool,
    mut child_key: Int,
) raises E -> Int:
    comptime Stored = S.Cases.Case[i]
    comptime In = reflect[Stored].field_types()
    comptime fields = reflect[Stored].field_count()
    comptime count = _candidates[S, C, False, i]()
    ref stored = frame.node[].get[i]()
    while True:
        comptime for t in range(count):
            comptime for f in range(fields):
                comptime if _new_at[S, C, R, False, i, t, f]():
                    if Int(frame.pc) == t * (fields + 1) + f:
                        comptime shape = _shape_of[S.Child, In[f]]()
                        comptime then = _step_after[S, C, R, False, i, t, f]()
                        comptime if shape == _ONE:
                            frame.pc = Int32(then)
                            _layered_record_child[S, memoize](
                                rebind[S.Child](reflect[Stored].field_ref[f](stored)),
                                child,
                                child_has_key,
                                child_key,
                            )
                            return _L_CHILD
                        elif shape == _MANY:
                            ref items = rebind[List[S.Child]](reflect[Stored].field_ref[f](stored))
                            if frame.sub < len(items):
                                _layered_record_child[S, memoize](
                                    items.unsafe_get(frame.sub), child, child_has_key, child_key
                                )
                                frame.sub += 1
                                return _L_CHILD
                            frame.sub = 0
                            frame.pc = Int32(then)
                        elif shape == _MAYBE:
                            frame.pc = Int32(then)
                            ref item = rebind[Optional[S.Child]](reflect[Stored].field_ref[f](stored))
                            if item:
                                _layered_record_child[S, memoize](
                                    item.unsafe_value(), child, child_has_key, child_key
                                )
                                return _L_CHILD
                        else:
                            comptime N = _array_len[S.Child, In[f]]()
                            ref fixed = rebind[Array[S.Child, N]](reflect[Stored].field_ref[f](stored))
                            if frame.sub < N:
                                _layered_record_child[S, memoize](
                                    fixed[frame.sub], child, child_has_key, child_key
                                )
                                frame.sub += 1
                                return _L_CHILD
                            frame.sub = 0
                            frame.pc = Int32(then)
            if Int(frame.pc) == t * (fields + 1) + fields:
                comptime j = _candidate[S, C, False, i, t]()
                comptime O = C.Sig[j].Out
                var out = _layered_call_candidate[S, C, R, E, X, i, t, j](frame, values, clauses, context)
                comptime if conforms_to(O, _Declinable):
                    var guarded = rebind_var[downcast[O, _Declinable]](out^)
                    if not guarded.accepted():
                        comptime if t + 1 < count:
                            frame.pc = Int32(_step_after[S, C, R, False, i, t + 1, -1]())
                        else:
                            abort("fp.match: no clause applies")
                    else:
                        values.shrink(frame.base)
                        values.push(rebind_var[R](guarded^.take()))
                        return _L_DONE
                else:
                    values.push(rebind_var[R](out^))
                    return _L_DONE


def _run_layered_impl[
    S: LayeredInductive, C: _ClauseSet, R: Value, E: Value, X: AnyType, Memo: Copyable & Deinitable, memoize: Bool
](
    root: S, clauses: C, context: X
) raises E -> R:
    comptime frame_cap = _small_inline_cap[_LayeredFrame[S], _SMALL_STACK_DEFAULT]()
    comptime val_cap = _small_inline_cap[R, _SMALL_STACK_DEFAULT]()
    var frames = _SmallStack[_LayeredFrame[S], frame_cap]()
    var values = _SmallStack[R, val_cap]()
    var memo = _LazyMemo[R, Memo, memoize]()
    var child = Pointer(to=root).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
    var child_has_key = False
    var child_key = 0
    while True:
        while True:
            comptime if memoize:
                if child_has_key:
                    var known = memo.lookup(child_key)
                    if known:
                        values.push(known.take())
                        break
            var sub = _LayeredFrame[S](child, child_has_key, child_key)
            sub.base = len(values)
            var tag = child[].tag()
            var outcome = -1
            comptime for i in range(S.Cases.count):
                if tag == i:
                    sub.ctor = UInt16(i)
                    sub.pc = Int32(_step_after[S, C, R, False, i, 0, -1]())
                    outcome = _layered_steps[S, C, R, E, X, memoize, i](
                        sub, values, clauses, context, child, child_has_key, child_key
                    )
                    break
            if outcome < 0:
                abort("fp.match: no active constructor")
            if outcome == _L_DONE:
                comptime if memoize:
                    if sub.has_memo:
                        memo.store(sub.memo_key, values.unsafe_get(len(values) - 1))
                break
            frames.push(sub^)
        while True:
            if not frames:
                return values.pop()
            ref top = frames.top()
            var ctor = Int(top.ctor)
            var outcome = -1
            comptime for i in range(S.Cases.count):
                comptime if _can_suspend[S, C, R, False, i]():
                    if ctor == i:
                        outcome = _layered_steps[S, C, R, E, X, memoize, i](
                            top, values, clauses, context, child, child_has_key, child_key
                        )
                        break
            if outcome == _L_CHILD:
                break
            comptime if memoize:
                if top.has_memo:
                    memo.store(top.memo_key, values.unsafe_get(len(values) - 1))
            frames.drop()


@always_inline
def _run_layered[S: LayeredInductive, C: _ClauseSet, R: Value, E: Value, X: AnyType](
    root: S, clauses: C, context: X
) raises E -> R:
    comptime memoize = conforms_to(S.Child, Identifiable) and conforms_to(R, Copyable)
    comptime Memo = downcast[R, Copyable & Deinitable] if memoize else _NoMemo
    comptime if memoize:
        comptime if conforms_to(S, _StrictTreeHint):
            if not rebind[downcast[S, _StrictTreeHint]](root)._may_share():
                return _run_layered_impl[S, C, R, E, X, _NoMemo, False](root, clauses, context)
        return _run_layered_impl[S, C, R, E, X, Memo, True](root, clauses, context)
    else:
        return _run_layered_impl[S, C, R, E, X, _NoMemo, False](root, clauses, context)


# ----------------------------------------------------------------- consuming fp.rewrite for OwnedNode[F]

def _owned_guarded[C: _ClauseSet, j: Int]() -> Bool:
    return conforms_to(C.Sig[j].Out, _MoveDeclinable)


comptime _OwnedOut[O: Value]: Value = downcast[O, _MoveDeclinable].Payload if conforms_to(O, _MoveDeclinable) else O


def _owned_applies[F: Data, C: _ClauseSet, i: Int, j: Int]() -> Bool:
    return C.Sig[j].First == F.Layer[OwnedNode[F]].Case[i]


def _owned_candidates[F: Data, C: _ClauseSet, i: Int]() -> Int:
    var count = 0
    comptime for j in range(C.count):
        comptime if _owned_applies[F, C, i, j]():
            count += 1
            comptime if not _owned_guarded[C, j]():
                return count
    return count


def _owned_candidate[F: Data, C: _ClauseSet, i: Int, t: Int]() -> Int:
    var seen = 0
    comptime for j in range(C.count):
        comptime if _owned_applies[F, C, i, j]():
            if seen == t:
                return j
            seen += 1
            comptime if not _owned_guarded[C, j]():
                return -1
    return -1


def _owned_reachable[F: Data, C: _ClauseSet, j: Int]() -> Bool:
    comptime S = F.Layer[OwnedNode[F]]
    comptime for i in range(S.count):
        comptime if _owned_applies[F, C, i, j]():
            var blocked = False
            comptime for k in range(j):
                comptime if _owned_applies[F, C, i, k]() and not _owned_guarded[C, k]():
                    blocked = True
            if not blocked:
                return True
    return False


def _admit_owned_rewrite[F: Data, C: _ClauseSet, E: Value]() -> Bool:
    """Compile-time admission rules for consuming `fp.rewrite` over `OwnedNode[F]`."""
    comptime assert _admit_data[F]()
    comptime S = F.Layer[OwnedNode[F]]
    comptime for j in range(C.count):
        comptime A = C.Sig[j].First
        comptime assert not (A == OwnedNode[F]), (
            "fp.rewrite: clause " + String(j) + " takes the whole value; a rewrite clause takes a constructor"
        )
        comptime found = _owned_ctor_index[F, A]()
        comptime assert found >= 0, (
            "fp.rewrite: clause " + String(j) + " takes " + _name[A]() + ", which is not a constructor of "
            + _name[F]() + " with OwnedNode children"
        )
        comptime Out = C.Sig[j].Out
        comptime assert not conforms_to(Out, _Declinable), (
            "fp.rewrite: clause " + String(j) + " uses fp.when (Guarded); consuming OwnedNode rewrites require when_owned (GuardedMove)"
        )
        comptime V = _OwnedOut[Out]
        comptime assert V == OwnedNode[F], (
            "fp.rewrite: clause " + String(j) + " returns " + _name[V]() + "; every rewrite clause returns "
            + _name[OwnedNode[F]]()
        )
        comptime if conforms_to(Out, _MoveDeclinable):
            comptime assert downcast[Out, _MoveDeclinable].Arg == A, (
                "fp.rewrite: clause " + String(j) + " returns a GuardedMove whose declined type does not match its parameter"
            )
        comptime assert _ErrorCompatible[E, C.Sig[j].Err], (
            "fp.rewrite: clause " + String(j) + " raises a different error type from an earlier clause; every clause raises one error type or none"
        )
        comptime assert _owned_reachable[F, C, j](), (
            "fp.rewrite: clause " + String(j) + " is never selected: an earlier clause for the same constructor cannot decline"
        )
    return True


def _owned_ctor_index[F: Data, A: AnyType]() -> Int:
    comptime S = F.Layer[OwnedNode[F]]
    comptime for i in range(S.count):
        comptime if S.Case[i] == A:
            return i
    return -1


@always_inline
def _restore_owned_children[F: Data, Stored: AnyType, val_cap: Int](
    mut payload: Stored, mut values: _SmallStack[OwnedNode[F], val_cap]
):
    """Move rewritten children back into `payload`'s detached slots in reverse declaration order."""
    comptime Fs = reflect[Stored].field_types()
    comptime count = reflect[Stored].field_count()
    comptime for fr in range(count):
        comptime f = count - 1 - fr
        comptime shape = _shape_of[OwnedNode[F], Fs[f]]()
        comptime if shape == _ONE:
            rebind[OwnedNode[F]](reflect[Stored].field_ref[f](payload)) = values.pop()
        elif shape == _MANY:
            ref items = rebind[List[OwnedNode[F]]](reflect[Stored].field_ref[f](payload))
            var idx = len(items)
            while idx > 0:
                idx -= 1
                items[idx] = values.pop()
        elif shape == _MAYBE:
            ref maybe = rebind[Optional[OwnedNode[F]]](reflect[Stored].field_ref[f](payload))
            if maybe:
                maybe.unsafe_value() = values.pop()
        elif shape == _FIXED:
            comptime N = _array_len[OwnedNode[F], Fs[f]]()
            ref fixed = rebind[Array[OwnedNode[F], N]](reflect[Stored].field_ref[f](payload))
            var idx = N
            while idx > 0:
                idx -= 1
                fixed[idx] = values.pop()


@always_inline
def _apply_owned_rules[F: Data, C: _ClauseSet, E: Value, i: Int](
    var node: OwnedNode[F], clauses: C
) raises E -> OwnedNode[F]:
    """Apply constructor `i`'s consuming rewrite rules to `node`; zero-alloc passthrough if none match."""
    comptime count = _owned_candidates[F, C, i]()
    comptime if count == 0:
        return node^
    else:
        comptime Stored = F.Layer[OwnedNode[F]].Case[i]
        var arg = node^.take_case[i]()
        comptime for t in range(count):
            comptime j = _owned_candidate[F, C, i, t]()
            comptime O = C.Sig[j].Out
            var out = _call_owned[C, j, E](clauses, rebind_var[downcast[C.Sig[j].First, Value]](arg^))
            comptime if conforms_to(O, _MoveDeclinable):
                var guarded = rebind_var[downcast[O, _MoveDeclinable]](out^)
                if guarded.accepted():
                    return rebind_var[OwnedNode[F]](guarded^.take())
                arg = rebind_var[Stored](guarded^.take_declined())
            else:
                return rebind_var[OwnedNode[F]](out^)
        return OwnedNode[F](arg^)


def _run_owned_rewrite[F: Data, C: _ClauseSet, E: Value](
    var root: OwnedNode[F], clauses: C
) raises E -> OwnedNode[F]:
    """Consuming bottom-up rewrite over `OwnedNode[F]` with zero copies and zero alloc for unmatched nodes."""
    comptime S = F.Layer[OwnedNode[F]]
    comptime frame_cap = _small_inline_cap[_OwnedNodeFrame[F], _SMALL_STACK_DEFAULT]()
    comptime val_cap = _small_inline_cap[OwnedNode[F], _SMALL_STACK_DEFAULT]()
    var frames = _SmallStack[_OwnedNodeFrame[F], frame_cap]()
    var values = _SmallStack[OwnedNode[F], val_cap]()
    var current = Optional[OwnedNode[F]](root^)
    while True:
        while True:
            var node = current.take()
            var ctor = node.tag()
            var pushed = False
            var matched = False
            comptime for i in range(S.count):
                if ctor == i:
                    matched = True
                    var field = 0
                    var sub = 0
                    var first_child = _detach_owned_node_child[F, S.Case[i]](node.get_mut[i](), field, sub)
                    if first_child:
                        frames.push(_OwnedNodeFrame[F](node^, ctor, field, sub))
                        current = first_child^
                        pushed = True
                    else:
                        values.push(_apply_owned_rules[F, C, E, i](node^, clauses))
                    break
            if not matched:
                abort("fp.rewrite: no active constructor")
            if not pushed:
                break
        while True:
            if not frames:
                return values.pop()
            ref top = frames.top()
            var ctor = Int(top.ctor)
            var field = Int(top.field)
            var sub = Int(top.sub)
            var descended = False
            var matched = False
            comptime for i in range(S.count):
                if ctor == i:
                    matched = True
                    var next_child = _detach_owned_node_child[F, S.Case[i]](top.node.get_mut[i](), field, sub)
                    if next_child:
                        top.field = UInt16(field)
                        top.sub = UInt32(sub)
                        current = next_child^
                        descended = True
                    else:
                        var node = frames.pop().into_node()
                        _restore_owned_children[F, S.Case[i]](node.get_mut[i](), values)
                        values.push(_apply_owned_rules[F, C, E, i](node^, clauses))
                    break
            if not matched:
                abort("fp.rewrite: invalid suspended frame tag")
            if descended:
                break
