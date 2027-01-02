"""The single-subject matcher: one loop over an explicit stack of pending values.

Everything a value's match does is planned at compile time from the clause
types: which clauses are tried for each constructor, which fields each one has
evaluated, and in what order. A frame is a value, a step number in that plan and
the height of the value stack where its children's results start. A child that
completes in one step, such as a leaf, is evaluated without a frame. A declining
guarded clause keeps the results it had evaluated, so no child is evaluated
twice for one value.
"""
from std.memory import MaybeUninit
from std.builtin.rebind import rebind_var, downcast
from std.os import abort
from std.sys.info import size_of
from fp.adt._fields import _FoldFields
from fp.adt._stack import _ExactStack, _SmallStack, _small_inline_cap, _SMALL_STACK_DEFAULT
from fp.adt.protocols import Data, LayeredInductive, Value
from fp.adt.reclaim import _FIELD, _ONE, _MANY, _MAYBE, _FIXED, _array_len, _is_array_of, _shape_of
from fp.adt._memo import _LazyMemo, _NoMemo
from fp.adt.data import Node, _shape, _admit_data
from fp.matching.clauses import Next, _Continuation, _Declinable, _MoveDeclinable
from fp._internal.errors import _ErrorCompatible, _forward, _forward_owned


trait _Signature:
    """A clause's native signature: one to three parameters, a result and an error."""

    comptime arity: Int
    comptime First: AnyType
    comptime Second: AnyType
    comptime Third: AnyType
    comptime Out: Value
    comptime Err: Value
    comptime Fn: TrivialRegisterPassable


struct _Absent(ImplicitlyCopyable):
    """The type of a parameter a signature does not have, and of an absent context."""

    def __init__(out self):
        pass


struct _Sig1[A: AnyType, O: Value, E: Value](_Signature):
    comptime arity = 1
    comptime First = Self.A
    comptime Second = _Absent
    comptime Third = _Absent
    comptime Out = Self.O
    comptime Err = Self.E
    comptime Fn = def(Self.A) raises Self.E thin -> Self.O


struct _OwnedSig1[A: Value, O: Value, E: Value](_Signature):
    comptime arity = 1
    comptime First = Self.A
    comptime Second = _Absent
    comptime Third = _Absent
    comptime Out = Self.O
    comptime Err = Self.E
    comptime Fn = def(var Self.A) raises Self.E thin -> Self.O


struct _Sig2[A: AnyType, B: AnyType, O: Value, E: Value](_Signature):
    comptime arity = 2
    comptime First = Self.A
    comptime Second = Self.B
    comptime Third = _Absent
    comptime Out = Self.O
    comptime Err = Self.E
    comptime Fn = def(Self.A, Self.B) raises Self.E thin -> Self.O


struct _Sig3[A: AnyType, B: AnyType, C: AnyType, O: Value, E: Value](_Signature):
    comptime arity = 3
    comptime First = Self.A
    comptime Second = Self.B
    comptime Third = Self.C
    comptime Out = Self.O
    comptime Err = Self.E
    comptime Fn = def(Self.A, Self.B, Self.C) raises Self.E thin -> Self.O


# Only thin function pointers are stored. Passing them by value and
# inlining construction and lookup keeps known targets direct on Metal,
# including at O0. Subject and payload borrows are unchanged.
trait _ClauseSet(TrivialRegisterPassable):
    """Clauses in order: their signatures, and the function of clause `j`."""

    comptime count: Int
    comptime Sig[j: Int]: _Signature

    def function[j: Int](self) -> Self.Sig[j].Fn:
        ...


struct _Nil(_ClauseSet):
    """No more clauses."""

    comptime count = 0
    comptime Sig[j: Int]: _Signature = _Sig1[_Absent, _NoResult, Never]

    def __init__(out self):
        pass

    def function[j: Int](self) -> Self.Sig[j].Fn:
        abort("fp.match: no clause")


struct _Cons[S: _Signature, Rest: _ClauseSet](_ClauseSet):
    """A clause followed by the remaining clauses."""

    comptime count = 1 + Self.Rest.count
    comptime Sig[j: Int]: _Signature = downcast[Self.S if j == 0 else Self.Rest.Sig[j - 1], _Signature]
    var head: Self.S.Fn
    var rest: Self.Rest

    @inline(.always)
    def __init__(out self, head: Self.S.Fn, rest: Self.Rest):
        self.head = head
        self.rest = rest

    @inline(.always)
    def function[j: Int](self) -> Self.Sig[j].Fn:
        return self._function_as[j, Self.Sig[j].Fn]()

    @inline(.always)
    def _function_as[j: Int, Fn: ImplicitlyCopyable & Deinitable](self) -> Fn:
        # Bind the exact function type before refining the conditional signature.
        comptime if j == 0:
            return rebind[Fn](self.head)
        else:
            return rebind[Fn](self.rest.function[j - 1]())


@inline(.always)
def _call[C: _ClauseSet, j: Int, E: Value](clauses: C, a: C.Sig[j].First) raises E -> C.Sig[j].Out:
    comptime T = C.Sig[j]
    return _forward[E](rebind[def(T.First) raises T.Err thin -> T.Out](clauses.function[j]()), a)


@inline(.always)
def _call_owned[C: _ClauseSet, j: Int, E: Value](
    clauses: C, var a: downcast[C.Sig[j].First, Value]
) raises E -> C.Sig[j].Out:
    comptime T = C.Sig[j]
    comptime FirstVal = downcast[T.First, Value]
    return _forward_owned[E](rebind[def(var FirstVal) raises T.Err thin -> T.Out](clauses.function[j]()), a^)


@inline(.always)
def _call[C: _ClauseSet, j: Int, E: Value](clauses: C, a: C.Sig[j].First, b: C.Sig[j].Second) raises E -> C.Sig[j].Out:
    comptime T = C.Sig[j]
    return _forward[E](rebind[def(T.First, T.Second) raises T.Err thin -> T.Out](clauses.function[j]()), a, b)


@inline(.always)
def _call[C: _ClauseSet, j: Int, E: Value](
    clauses: C, a: C.Sig[j].First, b: C.Sig[j].Second, c: C.Sig[j].Third
) raises E -> C.Sig[j].Out:
    comptime T = C.Sig[j]
    return _forward[E](rebind[def(T.First, T.Second, T.Third) raises T.Err thin -> T.Out](clauses.function[j]()), a, b, c)


struct _NoResult(Movable):
    """No clause produces a value."""
    pass


comptime _Inner[O: Value]: Value = downcast[O, _Declinable].Payload if conforms_to(O, _Declinable) else O
"""A clause's result with any guard removed."""

comptime _Pick[O: Value, Rest: Value]: Value = Rest if conforms_to(_Inner[O], _Continuation) else _Inner[O]
"""The first clause result that is a value rather than `Next`."""


# ----------------------------------------------------------------- fields

comptime _RAW = 0
comptime _FOLD = 1
comptime _FOLD_MANY = 2
comptime _FOLD_MAYBE = 3
comptime _FOLD_FIXED = 4
comptime _BAD = 5


def _mode_for[Child: Value, R: Value, Stored: AnyType, Wanted: AnyType]() -> Int:
    """How a stored field of handle `Child` reaches a clause declaring it as `Wanted`."""
    comptime if Stored == Child and Wanted == R:
        return _FOLD
    elif Stored == List[Child] and Wanted == List[R]:
        return _FOLD_MANY
    elif Stored == Optional[Child] and Wanted == Optional[R]:
        return _FOLD_MAYBE
    elif _is_array_of[Child, Stored]():
        comptime N = _array_len[Child, Stored]()
        comptime if Wanted == Array[R, N]:
            return _FOLD_FIXED
        elif Stored == Wanted:
            return _RAW
        return _BAD
    elif Stored == Wanted:
        return _RAW
    return _BAD


def _same_constructor[A: AnyType, B: AnyType]() -> Bool:
    comptime if not reflect[A].is_struct() or not reflect[B].is_struct():
        return False
    else:
        return reflect[A].base_name() == reflect[B].base_name() and reflect[A].field_count() == reflect[B].field_count()


def _children[F: Data, Stored: AnyType](value: Stored) -> Int:
    """The number of children a stored constructor holds."""
    var count = 0
    comptime Fs = reflect[Stored].field_types()
    comptime for f in range(reflect[Stored].field_count()):
        comptime shape = _shape[F, Fs[f]]()
        comptime if shape == _ONE:
            count += 1
        elif shape == _MANY:
            count += len(rebind[List[Node[F]]](reflect[Stored].field_ref[f](value)))
        elif shape == _MAYBE:
            count += 1 if rebind[Optional[Node[F]]](reflect[Stored].field_ref[f](value)) else 0
        elif shape == _FIXED:
            count += _array_len[Node[F], Fs[f]]()
    return count


def _child[F: Data, Stored: AnyType](ref value: Stored, index: Int) -> Pointer[Node[F], ImmUntrackedOrigin]:
    """Child `index` of a stored constructor, in field order."""
    var seen = 0
    comptime Fs = reflect[Stored].field_types()
    comptime for f in range(reflect[Stored].field_count()):
        comptime shape = _shape[F, Fs[f]]()
        comptime if shape == _ONE:
            if seen == index:
                return Pointer(to=rebind[Node[F]](reflect[Stored].field_ref[f](value))).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
            seen += 1
        elif shape == _MANY:
            ref items = rebind[List[Node[F]]](reflect[Stored].field_ref[f](value))
            if index < seen + len(items):
                return Pointer(to=items.unsafe_get(index - seen)).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
            seen += len(items)
        elif shape == _MAYBE:
            ref item = rebind[Optional[Node[F]]](reflect[Stored].field_ref[f](value))
            if item:
                if seen == index:
                    return Pointer(to=item.unsafe_value()).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
                seen += 1
        elif shape == _FIXED:
            comptime N = _array_len[Node[F], Fs[f]]()
            ref fixed = rebind[Array[Node[F], N]](reflect[Stored].field_ref[f](value))
            if index < seen + N:
                return Pointer(to=fixed[index - seen]).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
            seen += N
    abort("fp.match: child index out of range")


def _size_for[Child: Value, Stored: AnyType, f: Int](value: Stored) -> Int:
    """How many children field `f` of a stored constructor holds for handle type `Child`."""
    comptime shape = _shape_of[Child, reflect[Stored].field_types()[f]]()
    comptime if shape == _ONE:
        return 1
    elif shape == _MANY:
        return len(rebind[List[Child]](reflect[Stored].field_ref[f](value)))
    elif shape == _MAYBE:
        return 1 if rebind[Optional[Child]](reflect[Stored].field_ref[f](value)) else 0
    elif shape == _FIXED:
        return _array_len[Child, reflect[Stored].field_types()[f]]()
    return 0


def _unchanged[F: Data, Stored: AnyType](new: Stored, old: Stored) -> Bool:
    """Whether a rebuilt constructor holds the same children as the stored one."""
    for k in range(_children[F](old)):
        if not (_child[F](new, k)[] is _child[F](old, k)[]):
            return False
    return True


# ----------------------------------------------------------------- plans
#
# The candidates for constructor `i` are the clauses that apply to it, in order,
# up to the first that cannot decline; in a rewrite, the rebuild fallback
# (`C.count`) follows when every clause can decline. Candidate `t` evaluates the
# fields it takes evaluated that no earlier candidate evaluated, in field order,
# and their results are pushed on the value stack. Which results a frame holds,
# and in what order, is therefore known at compile time for every candidate.
#
# A frame's state is a step number: `t * (fields + 1) + f` evaluates field `f`
# for candidate `t`, and `t * (fields + 1) + fields` calls the candidate.
#
# Flat matches also use the clause order for coverage and reachability.
# Only recursive subjects need the field and suspension plan below.

trait _ClauseTest:
    """Which clauses apply at one constructor or combination of tags."""
    comptime Clauses: _ClauseSet
    comptime consuming: Bool = False
    comptime applies[j: Int]: Bool


@fieldwise_init
struct _ClauseOrder[n: Int](Copyable):
    """Compile-time indices and the first unconditional match, or n."""
    var indices: Array[Int, Self.n]
    var count: Int
    var stop: Int


def _order[D: _ClauseTest]() -> _ClauseOrder[D.Clauses.count]:
    comptime C = D.Clauses
    var order = _ClauseOrder[C.count](Array[Int, C.count](fill=-1), 0, C.count)
    comptime for j in range(C.count):
        comptime if D.applies[j]:
            order.indices[order.count] = j
            order.count += 1
            comptime if not _guarded[C, j, D.consuming]():
                order.stop = j
                break
    return order^


comptime _Reaches[D: _ClauseTest, j: Int] = D.applies[j] and _order[D]().stop >= j
comptime _Covered[D: _ClauseTest] = _order[D]().stop < D.Clauses.count


def _accepts_constructor[A: AnyType, Stored: AnyType, consuming: Bool]() -> Bool:
    # A borrowed clause can request evaluated children. A consuming clause
    # must take the stored constructor exactly so a decline can return it.
    comptime if consuming:
        return A == Stored
    else:
        return _same_constructor[A, Stored]()


struct _Constructor[S: LayeredInductive, C: _ClauseSet, i: Int, owned: Bool = False](_ClauseTest):
    comptime Clauses = Self.C
    comptime consuming = Self.owned
    comptime applies[j: Int] = (
        (not Self.owned and Self.C.Sig[j].First == Self.S)
        or _accepts_constructor[Self.C.Sig[j].First, Self.S.Cases.Case[Self.i], Self.owned]()
    )


def _candidate[S: LayeredInductive, C: _ClauseSet, rewrite: Bool, i: Int, t: Int]() -> Int:
    """Only borrowed rewrites schedule a rebuild as an extra candidate."""
    comptime order = _order[_Constructor[S, C, i]]()
    comptime if t < order.count:
        comptime j = order.indices[t]
        return j
    elif t == order.count and t < _candidates[S, C, rewrite, i]():
        return C.count
    return -1


def _candidates[S: LayeredInductive, C: _ClauseSet, rewrite: Bool, i: Int]() -> Int:
    comptime D = _Constructor[S, C, i]
    return _order[D]().count + Int(rewrite and not _Covered[D])


def _folds[S: LayeredInductive, C: _ClauseSet, R: Value, rewrite: Bool, i: Int, t: Int, f: Int]() -> Bool:
    """Whether candidate `t` takes field `f` of constructor `i` evaluated."""
    comptime Stored = S.Cases.Case[i]
    comptime In = reflect[Stored].field_types()
    comptime j = _candidate[S, C, rewrite, i, t]()
    comptime if j < 0:
        return False
    elif rewrite or j == C.count:
        # A rewrite evaluates every child before any clause sees the value.
        return _shape_of[S.Child, In[f]]() != _FIELD
    else:
        comptime A = C.Sig[j].First
        comptime if A == S:
            return False
        else:
            return _mode_for[S.Child, R, In[f], reflect[A].field_types()[f]]() != _RAW


def _takes[S: LayeredInductive, C: _ClauseSet, R: Value, rewrite: Bool, i: Int, t: Int]() -> Bool:
    """Whether candidate `t` takes any field evaluated."""
    comptime for f in range(reflect[S.Cases.Case[i]].field_count()):
        comptime if _folds[S, C, R, rewrite, i, t, f]():
            return True
    return False


def _can_suspend[S: LayeredInductive, C: _ClauseSet, R: Value, rewrite: Bool, i: Int]() -> Bool:
    """Whether constructor `i` can suspend awaiting a folded child."""
    comptime for t in range(_candidates[S, C, rewrite, i]()):
        comptime if _takes[S, C, R, rewrite, i, t]():
            return True
    return False


def _raw_single_plan[S: LayeredInductive, C: _ClauseSet, R: Value]() -> Bool:
    """Whether a single-subject `LayeredInductive` match neither folds any child nor continues with `Next`."""
    comptime if _any_continuation[C]():
        return False
    comptime for i in range(S.Cases.count):
        comptime if _can_suspend[S, C, R, False, i]():
            return False
        comptime for t in range(_candidates[S, C, False, i]()):
            comptime j = _candidate[S, C, False, i, t]()
            comptime A = C.Sig[j].First
            comptime if not (A == S or A == S.Cases.Case[i]):
                return False
    return True


def _raw_single[F: Data, C: _ClauseSet, R: Value]() -> Bool:
    """Whether a single-`Node` match neither folds any child nor continues with `Next`."""
    return _raw_single_plan[Node[F], C, R]()


def _new_at[S: LayeredInductive, C: _ClauseSet, R: Value, rewrite: Bool, i: Int, t: Int, f: Int]() -> Bool:
    """Whether candidate `t` is the first to take field `f` evaluated, so evaluates it."""
    comptime if not _folds[S, C, R, rewrite, i, t, f]():
        return False
    comptime for s in range(t):
        comptime if _folds[S, C, R, rewrite, i, s, f]():
            return False
    return True


def _step_after[S: LayeredInductive, C: _ClauseSet, R: Value, rewrite: Bool, i: Int, t: Int, f: Int]() -> Int:
    """The step that follows field `f` of candidate `t`: the next field it evaluates, or its call."""
    comptime fields = reflect[S.Cases.Case[i]].field_count()
    comptime for g in range(fields):
        comptime if g > f and _new_at[S, C, R, rewrite, i, t, g]():
            return t * (fields + 1) + g
    return t * (fields + 1) + fields


def _offset[S: LayeredInductive, C: _ClauseSet, R: Value, rewrite: Bool, i: Int, t: Int, f: Int](value: S.Cases.Case[i]) -> Int:
    """Where the results of field `f` start among a frame's results, at candidate `t`."""
    comptime fields = reflect[S.Cases.Case[i]].field_count()
    var offset = 0
    comptime for s in range(t + 1):
        comptime for g in range(fields):
            comptime if _new_at[S, C, R, rewrite, i, s, g]():
                comptime if _new_at[S, C, R, rewrite, i, s, f]() and g >= f:
                    return offset
                offset += _size_for[S.Child, S.Cases.Case[i], g](value)
    abort("fp.match: field not evaluated")


@always_inline
def _copy_unfolded_fields[
    o: MutOrigin, //, S: LayeredInductive, C: _ClauseSet, R: Value, rewrite: Bool, i: Int, t: Int, A: AnyType
](stored: S.Cases.Case[i], memory: Pointer[UInt8, o]):
    """Copy every non-folded field of `stored` into the uninitialized clause argument at `memory`."""
    comptime Stored = S.Cases.Case[i]
    comptime In = reflect[Stored].field_types()
    comptime Want = reflect[A].field_types()
    comptime for f in range(reflect[Stored].field_count()):
        comptime if not _folds[S, C, R, rewrite, i, t, f]():
            comptime T = downcast[Want[f], Movable]
            comptime assert conforms_to(In[f], Copyable), (
                "fp.match: field " + String(reflect[Stored].field_names()[f]) + " of " + reflect[Stored].base_name()
                + " is copied into the clause argument and must be Copyable")
            var target = memory.unsafe_offset(reflect[A].field_offset[index=f]()).unsafe_bitcast[T]()
            target.unsafe_write(rebind_var[T](rebind[downcast[In[f], Copyable]](reflect[Stored].field_ref[f](stored)).copy()))


def _copy_stack_val[R: Value, val_cap: Int](values: _SmallStack[R, val_cap], at: Int) -> R:
    return rebind_var[R](rebind[downcast[R, Copyable]](values.unsafe_get(at)).copy())


def _argument[S: LayeredInductive, C: _ClauseSet, R: Value, rewrite: Bool, i: Int, t: Int, A: AnyType, keep: Bool, val_cap: Int](
    value: S.Cases.Case[i], mut values: _SmallStack[R, val_cap], base: Int
) -> downcast[A, Value]:
    """The argument of candidate `t`: evaluated fields from the value stack, the others copied.

    Without `keep` the frame's results are popped, last first: the ones the
    candidate takes move into the argument and the others are released. With
    `keep` (a candidate that may decline) they are copied and stay.
    """
    comptime Stored = S.Cases.Case[i]
    comptime In = reflect[Stored].field_types()
    comptime Want = reflect[A].field_types()
    comptime fields = reflect[Stored].field_count()
    comptime assert conforms_to(A, Value), "fp.match: a clause parameter that evaluates fields must be Movable"
    var slot = MaybeUninit[downcast[A, Value]]()
    var memory = slot.unsafe_ptr().unsafe_bitcast[UInt8]()
    _copy_unfolded_fields[S, C, R, rewrite, i, t, A](value, memory)
    comptime if keep:
        comptime assert conforms_to(R, Copyable), "fp.match: a guarded clause that evaluates fields needs a Copyable result"
        comptime for f in range(fields):
            comptime if _folds[S, C, R, rewrite, i, t, f]():
                comptime T = downcast[Want[f], Movable]
                comptime shape = _shape_of[S.Child, In[f]]()
                var target = memory.unsafe_offset(reflect[A].field_offset[index=f]()).unsafe_bitcast[T]()
                var at = base + _offset[S, C, R, rewrite, i, t, f](value)
                comptime if shape == _ONE:
                    target.unsafe_write(rebind_var[T](_copy_stack_val(values, at)))
                elif shape == _MANY:
                    var count = _size_for[S.Child, Stored, f](value)
                    var items = List[R](capacity=count)
                    for k in range(count):
                        items.append(_copy_stack_val(values, at + k))
                    target.unsafe_write(rebind_var[T](items^))
                elif shape == _MAYBE:
                    var item = Optional[R]()
                    if _size_for[S.Child, Stored, f](value) > 0:
                        item = Optional[R](_copy_stack_val(values, at))
                    target.unsafe_write(rebind_var[T](item^))
                else:
                    comptime N = _array_len[S.Child, In[f]]()
                    var fixed = Array[R, N](uninitialized=True)
                    for k in range(N):
                        fixed.unsafe_ptr().unsafe_offset(k).unsafe_write(_copy_stack_val(values, at + k))
                    target.unsafe_write(rebind_var[T](fixed^))
    else:
        comptime for sr in range(t + 1):
            comptime s = t - sr
            comptime for gr in range(fields):
                comptime g = fields - 1 - gr
                comptime if _new_at[S, C, R, rewrite, i, s, g]():
                    comptime if _folds[S, C, R, rewrite, i, t, g]():
                        comptime T = downcast[Want[g], Movable]
                        comptime shape = _shape_of[S.Child, In[g]]()
                        var target = memory.unsafe_offset(reflect[A].field_offset[index=g]()).unsafe_bitcast[T]()
                        comptime if shape == _ONE:
                            target.unsafe_write(rebind_var[T](values.pop()))
                        elif shape == _MANY:
                            var count = _size_for[S.Child, Stored, g](value)
                            var items = List[R](capacity=count)
                            for _ in range(count):
                                items.append(values.pop())
                            items.reverse()
                            target.unsafe_write(rebind_var[T](items^))
                        elif shape == _MAYBE:
                            var item = Optional[R]()
                            if _size_for[S.Child, Stored, g](value) > 0:
                                item = Optional[R](values.pop())
                            target.unsafe_write(rebind_var[T](item^))
                        else:
                            comptime N = _array_len[S.Child, In[g]]()
                            var fixed = Array[R, N](uninitialized=True)
                            var k = N
                            while k > 0:
                                k -= 1
                                fixed.unsafe_ptr().unsafe_offset(k).unsafe_write(values.pop())
                            target.unsafe_write(rebind_var[T](fixed^))
                    else:
                        for _ in range(_size_for[S.Child, Stored, g](value)):
                            _ = values.pop()
    return slot^.unsafe_assume_init()


# ----------------------------------------------------------------- admission

def _name[T: AnyType]() -> String:
    """A type's name for a diagnostic."""
    return String(reflect[T].name())


def _guarded[C: _ClauseSet, j: Int, consuming: Bool = False]() -> Bool:
    comptime if consuming:
        return conforms_to(C.Sig[j].Out, _MoveDeclinable)
    else:
        return conforms_to(C.Sig[j].Out, _Declinable)


def _any_continuation[C: _ClauseSet]() -> Bool:
    """Whether any clause in `C` can return `Next`."""
    comptime for j in range(C.count):
        comptime if conforms_to(_Inner[C.Sig[j].Out], _Continuation):
            return True
    return False


def _reachable[S: LayeredInductive, C: _ClauseSet, j: Int, consuming: Bool = False]() -> Bool:
    comptime for i in range(S.Cases.count):
        comptime if _Reaches[_Constructor[S, C, i, consuming], j]:
            return True
    return False


def _first_constructor[S: LayeredInductive, A: AnyType, consuming: Bool = False]() -> Int:
    comptime for i in range(S.Cases.count):
        comptime if _accepts_constructor[A, S.Cases.Case[i], consuming]():
            return i
    return -1


def _admit_plan[S: LayeredInductive, C: _ClauseSet, R: Value, E: Value, X: AnyType, rewrite: Bool, allow_next: Bool]() -> Bool:
    """Canonical compile-time admission rules for recursive `fp.match` and `fp.rewrite`."""
    comptime assert _admit_data[S.Of]()
    comptime assert not (R == _NoResult), "fp.match: every clause continues with Next; at least one must produce a value"
    comptime for j in range(C.count):
        comptime A = C.Sig[j].First
        comptime known = A == S or _first_constructor[S, A]() >= 0
        comptime assert known, (
            "fp.match: clause " + String(j) + " takes " + _name[A]() + ", which is not a constructor of "
            + _name[S.Of]() + " or " + _name[S]()
        )
        comptime if known and not (A == S):
            comptime Stored = S.Cases.Case[_first_constructor[S, A]()]
            comptime In = reflect[Stored].field_types()
            comptime Want = reflect[A].field_types()
            comptime for f in range(reflect[Stored].field_count()):
                comptime assert _mode_for[S.Child, R, In[f], Want[f]]() != _BAD, (
                    "fp.match: clause " + String(j) + " declares field " + String(reflect[Stored].field_names()[f])
                    + " of " + reflect[Stored].base_name() + " as " + _name[Want[f]]() + "; it must be "
                    + _name[In[f]]() + ", or the result type " + _name[R]() + " for a recursive field"
                )
        comptime V = _Inner[C.Sig[j].Out]
        comptime if allow_next:
            comptime assert V == R or V == Next[downcast[S, ImplicitlyCopyable & Deinitable]], (
                "fp.match: clause " + String(j) + " returns " + _name[V]() + "; every clause returns "
                + _name[R]() + " or Next"
            )
        else:
            comptime assert not conforms_to(V, _Continuation), (
                "fp.match: clause " + String(j) + " returns Next; Next continues with a smaller Node, "
                + "and requires Node[F]"
            )
            comptime assert V == R, (
                "fp.match: clause " + String(j) + " returns " + _name[V]() + "; every clause returns " + _name[R]()
            )
        comptime assert _ErrorCompatible[E, C.Sig[j].Err], (
            "fp.match: clause " + String(j) + " raises a different error type from an earlier clause; every clause raises one error type or none"
        )
        comptime assert _reachable[S, C, j](), (
            "fp.match: clause " + String(j) + " is never selected: an earlier clause for the same constructors cannot decline"
        )
        comptime if not (X == _Absent):
            comptime assert C.Sig[j].Second == X, (
                "fp.match: clause " + String(j) + " takes " + _name[C.Sig[j].Second]() + " as its second parameter; the context is "
                + _name[X]()
            )
    comptime if rewrite:
        comptime for j in range(C.count):
            comptime assert not (C.Sig[j].First == S), (
                "fp.rewrite: clause " + String(j) + " takes the whole value; a rewrite clause takes a constructor"
            )
    else:
        comptime for i in range(S.Cases.count):
            comptime assert _Covered[_Constructor[S, C, i]], (
                "fp.match: constructor " + reflect[S.Cases.Case[i]].base_name() + " has no clause that cannot decline"
            )
    return True


def _admit[F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType, rewrite: Bool]() -> Bool:
    """The compile-time rules of a `Node[F]` match; each failure names the clause or constructor."""
    return _admit_plan[Node[F], C, R, E, X, rewrite, True]()


def _any_guard[C: _ClauseSet]() -> Bool:
    """Whether any clause in `C` is guarded (`fp.when`)."""
    comptime for j in range(C.count):
        comptime if _guarded[C, j]():
            return True
    return False


struct _MatchedFields[F: Data, C: _ClauseSet, R: Value](_FoldFields):
    comptime Child = Node[Self.F]
    comptime count = Self.F.Layer[Self.Child].count
    comptime Case[i: Int] = Self.F.Layer[Self.Child].Case[i]

    @staticmethod
    def selected[i: Int, f: Int]() -> Bool:
        return _folds[Node[Self.F], Self.C, Self.R, False, i, 0, f]()


def _fast_fold_eligible[F: Data, C: _ClauseSet, R: Value, rewrite: Bool]() -> Bool:
    """Whether `_run` can lower into the 16-byte raw-handle fast-fold engine.

    Eligible whenever there is no `rewrite`, no `Next`, no `fp.when` guards,
    and every folded recursive field is a direct `_ONE` child (non-folded
    `List[Node]`/`Optional[Node]` fields remain eligible).
    """
    comptime if rewrite or _any_continuation[C]() or _any_guard[C]():
        return False
    return _MatchedFields[F, C, R].fixed()


comptime _PACKED_SECOND_BIT = 8


def _max_folded_arity[F: Data, C: _ClauseSet, R: Value]() -> Int:
    """Maximum number of folded fields across all constructors of `F`."""
    comptime S = F.Layer[Node[F]]
    var best = 0
    comptime for i in range(S.count):
        comptime a = _MatchedFields[F, C, R].arity[i]()
        if a > best:
            best = a
    return best


def _val_inline_cap[R: Value, max_arity: Int]() -> Int:
    """Inline stack slot count for `_run_fast` values (capped at <= 2 KB on the native stack)."""
    comptime if max_arity <= 1 or size_of[R]() == 0:
        return 0
    return _small_inline_cap[R]()


struct _FastFrame(Movable):
    """Compact 16-byte frame for fixed-arity unguarded folds without `Next`.

    Used when `memoize == True`, `S.count > 8`, or `max_folded_arity > 2`.
    Unmemoized folds with `S.count <= 8` and `max_folded_arity <= 2` pack the
    1-bit child-ordinal flag into bit 3 of the 16-byte-aligned raw handle word
    (`_FrameSlot[True] = Int`, 8 bytes/frame).
    """

    var raw: Int
    var field: UInt8
    var shared: Bool

    @always_inline
    def __init__(out self, raw: Int, field: UInt8, shared: Bool):
        self.raw = raw
        self.field = field
        self.shared = shared


comptime _FrameSlot[packed: Bool]: Value = Int if packed else _FastFrame


@always_inline
def _push_fast_frame[packed: Bool, frame_cap: Int](
    mut frames: _ExactStack[_FrameSlot[packed], frame_cap], cur_raw: Int, is_shared: Bool
):
    comptime if packed:
        frames.push(rebind_var[_FrameSlot[packed]](cur_raw))
    else:
        frames.push(rebind_var[_FrameSlot[packed]](_FastFrame(cur_raw, UInt8(1), is_shared)))


@always_inline
def _eval_leaf_case[F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType, i: Int](
    node: Node[F], clauses: C, context: X
) raises E -> R:
    """Evaluate a 0-folded-child constructor directly without touching `values`."""
    comptime j = _candidate[Node[F], C, False, i, 0]()
    comptime A = C.Sig[j].First
    comptime Stored = F.Layer[Node[F]].Case[i]
    comptime if A == Node[F]:
        return rebind_var[R](_invoke[C, j, E](clauses, rebind[A](node), context))
    elif A == Stored:
        return rebind_var[R](_invoke[C, j, E](clauses, rebind[A](node._get[i]()), context))
    else:
        comptime assert conforms_to(A, Value), "fp.match: a clause parameter that constructs a value must be Movable"
        var slot = MaybeUninit[downcast[A, Value]]()
        var memory = slot.unsafe_ptr().unsafe_bitcast[UInt8]()
        _copy_unfolded_fields[Node[F], C, R, False, i, 0, A](node._get[i](), memory)
        var arg = slot^.unsafe_assume_init()
        return rebind_var[R](_invoke[C, j, E](clauses, rebind[A](arg), context))


@always_inline
def _eval_leaf_dispatch[F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType](
    node: Node[F], tag: Int, clauses: C, context: X
) raises E -> R:
    comptime S = F.Layer[Node[F]]
    comptime for i in range(S.count):
        comptime if _MatchedFields[F, C, R].arity[i]() == 0:
            if tag == i:
                return _eval_leaf_case[F, C, R, E, X, i](node, clauses, context)
    abort("fp.match: invalid leaf tag")


@always_inline
def _invoke_fast[F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType, i: Int, val_cap: Int](
    node: Node[F], mut values: _ExactStack[R, val_cap], var last: R, clauses: C, context: X
) raises E -> R:
    """Build constructor `i`'s folded argument using `last` (acc register) + top `arity - 1` values."""
    comptime j = _candidate[Node[F], C, False, i, 0]()
    comptime A = C.Sig[j].First
    comptime Stored = F.Layer[Node[F]].Case[i]
    comptime Want = reflect[A].field_types()
    comptime fields = reflect[Stored].field_count()
    comptime last_f = _MatchedFields[F, C, R].field_at[i, _MatchedFields[F, C, R].arity[i]() - 1]()
    comptime assert conforms_to(A, Value), "fp.match: a clause parameter that evaluates fields must be Movable"
    var slot = MaybeUninit[downcast[A, Value]]()
    var memory = slot.unsafe_ptr().unsafe_bitcast[UInt8]()
    _copy_unfolded_fields[Node[F], C, R, False, i, 0, A](node._get[i](), memory)
    comptime for gr in range(fields):
        comptime g = fields - 1 - gr
        comptime if g != last_f and _folds[Node[F], C, R, False, i, 0, g]():
            comptime T = downcast[Want[g], Movable]
            var target = memory.unsafe_offset(reflect[A].field_offset[index=g]()).unsafe_bitcast[T]()
            target.unsafe_write(rebind_var[T](values.pop()))
    comptime LastT = downcast[Want[last_f], Movable]
    memory.unsafe_offset(reflect[A].field_offset[index=last_f]()).unsafe_bitcast[LastT]().unsafe_write(
        rebind_var[LastT](last^)
    )
    var arg = slot^.unsafe_assume_init()
    return rebind_var[R](_invoke[C, j, E](clauses, rebind[A](arg), context))


@always_inline
def _invoke_fast_pair[F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType, i: Int](
    node: Node[F], var prev: R, var last: R, clauses: C, context: X
) raises E -> R:
    """Build a binary folded constructor's argument straight from `(prev, last)` with zero `values` touch."""
    comptime j = _candidate[Node[F], C, False, i, 0]()
    comptime A = C.Sig[j].First
    comptime Want = reflect[A].field_types()
    comptime first_f = _MatchedFields[F, C, R].field_at[i, 0]()
    comptime last_f = _MatchedFields[F, C, R].field_at[i, 1]()
    comptime assert conforms_to(A, Value), "fp.match: a clause parameter that evaluates fields must be Movable"
    var slot = MaybeUninit[downcast[A, Value]]()
    var memory = slot.unsafe_ptr().unsafe_bitcast[UInt8]()
    _copy_unfolded_fields[Node[F], C, R, False, i, 0, A](node._get[i](), memory)
    comptime FirstT = downcast[Want[first_f], Movable]
    memory.unsafe_offset(reflect[A].field_offset[index=first_f]()).unsafe_bitcast[FirstT]().unsafe_write(
        rebind_var[FirstT](prev^)
    )
    comptime LastT = downcast[Want[last_f], Movable]
    memory.unsafe_offset(reflect[A].field_offset[index=last_f]()).unsafe_bitcast[LastT]().unsafe_write(
        rebind_var[LastT](last^)
    )
    var arg = slot^.unsafe_assume_init()
    return rebind_var[R](_invoke[C, j, E](clauses, rebind[A](arg), context))


@always_inline
def _descend_fast[
    F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType,
    Memo: Copyable & Deinitable, memoize: Bool, packed: Bool, frame_cap: Int,
](
    mut cur_raw: Int,
    mut frames: _ExactStack[_FrameSlot[packed], frame_cap],
    mut memo: _LazyMemo[R, Memo, memoize],
    clauses: C,
    context: X,
) raises E -> R:
    """Descend from `cur_raw` until a leaf or memo hit produces an `R` directly."""
    comptime S = F.Layer[Node[F]]
    while True:
        ref node = Node[F]._borrow_raw(cur_raw)
        var is_shared = False
        comptime if memoize:
            if node._shared():
                var known = memo.lookup(node._address())
                if known:
                    return known.take()
                is_shared = True
        var tag = node._tag()
        comptime for i in range(S.count):
            var hit = True
            comptime if i + 1 < S.count:
                hit = (tag == i)
            if hit:
                comptime arity = _MatchedFields[F, C, R].arity[i]()
                comptime if arity == 0:
                    var res = _eval_leaf_case[F, C, R, E, X, i](node, clauses, context)
                    comptime if memoize:
                        if is_shared:
                            memo.store(node._address(), res)
                    return res^
                else:
                    comptime f0 = _MatchedFields[F, C, R].field_at[i, 0]()
                    var next_raw = rebind[Node[F]](reflect[S.Case[i]].field_ref[f0](node._get[i]()))._raw_bits()
                    _push_fast_frame[packed, frame_cap](frames, cur_raw, is_shared)
                    cur_raw = next_raw
                break


@always_inline
def _eval_leaf_memoized[
    F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType, Memo: Copyable & Deinitable, memoize: Bool
](
    rnode: Node[F],
    rtag: Int,
    mut memo: _LazyMemo[R, Memo, memoize],
    clauses: C,
    context: X,
) raises E -> R:
    comptime if memoize:
        if rnode._shared():
            var known = memo.lookup(rnode._address())
            if known:
                return known.take()
            var val = _eval_leaf_dispatch[F, C, R, E, X](rnode, rtag, clauses, context)
            memo.store(rnode._address(), val)
            return val^
    return _eval_leaf_dispatch[F, C, R, E, X](rnode, rtag, clauses, context)


@always_inline
def _complete_fast_frame[
    F: Data, R: Value, Memo: Copyable & Deinitable, memoize: Bool, packed: Bool, frame_cap: Int
](
    mut frames: _ExactStack[_FrameSlot[packed], frame_cap],
    mut memo: _LazyMemo[R, Memo, memoize],
    var res: R,
) -> R:
    comptime if memoize and not packed:
        ref top = rebind[_FastFrame](frames.top())
        if top.shared:
            memo.store(Node[F]._borrow_raw(top.raw)._address(), res)
    frames.drop()
    return res^


@always_inline
def _unwind_fast[
    F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType,
    Memo: Copyable & Deinitable, memoize: Bool, packed: Bool, frame_cap: Int, val_cap: Int,
](
    mut frames: _ExactStack[_FrameSlot[packed], frame_cap],
    mut values: _ExactStack[R, val_cap],
    var acc: R,
    mut cur_raw: Int,
    mut memo: _LazyMemo[R, Memo, memoize],
    clauses: C,
    context: X,
) raises E -> Optional[R]:
    """Unwind completed ancestor frames in-place without `Optional` per step; returns `None` on descent."""
    comptime S = F.Layer[Node[F]]
    comptime suspended = _MatchedFields[F, C, R].suspending()
    comptime susp_count = suspended[0]
    comptime last_susp = suspended[1]
    while frames:
        comptime if packed and susp_count > 1:
            var word = rebind[Int](frames.top())
            var state = word & 15
            var p_raw = word & ~_PACKED_SECOND_BIT
            ref pnode = Node[F]._borrow_raw(p_raw)
            comptime for i in range(S.count):
                comptime arity = _MatchedFields[F, C, R].arity[i]()
                comptime if arity == 1:
                    var hit = True
                    comptime if i != last_susp:
                        hit = (state == i)
                    if hit:
                        var res = _invoke_fast[F, C, R, E, X, i, val_cap](pnode, values, acc^, clauses, context)
                        frames.drop()
                        acc = res^
                        break
                elif arity == 2:
                    if state == i:
                        comptime f1 = _MatchedFields[F, C, R].field_at[i, 1]()
                        var next_raw = rebind[Node[F]](reflect[S.Case[i]].field_ref[f1](pnode._get[i]()))._raw_bits()
                        ref rnode = Node[F]._borrow_raw(next_raw)
                        var rtag = rnode._tag()
                        if _MatchedFields[F, C, R].is_leaf(rtag):
                            var r_val = _eval_leaf_dispatch[F, C, R, E, X](rnode, rtag, clauses, context)
                            var res = _invoke_fast_pair[F, C, R, E, X, i](pnode, acc^, r_val^, clauses, context)
                            frames.drop()
                            acc = res^
                            break
                        values.push(acc^)
                        frames.top() = rebind[type_of(frames.top())](word | _PACKED_SECOND_BIT)
                        cur_raw = next_raw
                        return None
                    var hit_second = True
                    comptime if i != last_susp:
                        hit_second = (state == (i | _PACKED_SECOND_BIT))
                    if hit_second:
                        var res = _invoke_fast[F, C, R, E, X, i, val_cap](pnode, values, acc^, clauses, context)
                        frames.drop()
                        acc = res^
                        break
        else:
            var p_raw: Int
            var tag: Int
            var is_first_binary: Bool
            comptime if packed:
                var word = rebind[Int](frames.top())
                tag = last_susp
                is_first_binary = (word & _PACKED_SECOND_BIT) == 0
                p_raw = word & ~_PACKED_SECOND_BIT
            else:
                ref top = rebind[_FastFrame](frames.top())
                p_raw = top.raw
                tag = Node[F]._borrow_raw(p_raw)._tag()
                is_first_binary = top.field == 1
            ref pnode = Node[F]._borrow_raw(p_raw)
            comptime for i in range(S.count):
                comptime if _MatchedFields[F, C, R].arity[i]() > 0:
                    var hit = True
                    comptime if i != last_susp:
                        hit = (tag == i)
                    if hit:
                        comptime arity = _MatchedFields[F, C, R].arity[i]()
                        comptime if arity == 1:
                            var res = _invoke_fast[F, C, R, E, X, i, val_cap](pnode, values, acc^, clauses, context)
                            acc = _complete_fast_frame[F, R, Memo, memoize, packed, frame_cap](frames, memo, res^)
                        elif arity == 2:
                            if is_first_binary:
                                comptime f1 = _MatchedFields[F, C, R].field_at[i, 1]()
                                var next_raw = rebind[Node[F]](reflect[S.Case[i]].field_ref[f1](pnode._get[i]()))._raw_bits()
                                ref rnode = Node[F]._borrow_raw(next_raw)
                                var rtag = rnode._tag()
                                if _MatchedFields[F, C, R].is_leaf(rtag):
                                    var r_val = _eval_leaf_memoized[F, C, R, E, X, Memo, memoize](
                                        rnode, rtag, memo, clauses, context
                                    )
                                    var res = _invoke_fast_pair[F, C, R, E, X, i](pnode, acc^, r_val^, clauses, context)
                                    acc = _complete_fast_frame[F, R, Memo, memoize, packed, frame_cap](frames, memo, res^)
                                else:
                                    values.push(acc^)
                                    comptime if packed:
                                        frames.top() = rebind[type_of(frames.top())](rebind[Int](frames.top()) | _PACKED_SECOND_BIT)
                                    else:
                                        rebind[_FastFrame](frames.top()).field = UInt8(2)
                                    cur_raw = next_raw
                                    return None
                            else:
                                var res = _invoke_fast[F, C, R, E, X, i, val_cap](pnode, values, acc^, clauses, context)
                                acc = _complete_fast_frame[F, R, Memo, memoize, packed, frame_cap](frames, memo, res^)
                        else:
                            var next_ord = Int(rebind[_FastFrame](frames.top()).field)
                            if next_ord < arity:
                                var next_raw = 0
                                comptime for ord in range(1, arity):
                                    if next_ord == ord:
                                        comptime fk = _MatchedFields[F, C, R].field_at[i, ord]()
                                        next_raw = rebind[Node[F]](reflect[S.Case[i]].field_ref[fk](pnode._get[i]()))._raw_bits()
                                ref rnode = Node[F]._borrow_raw(next_raw)
                                var rtag = rnode._tag()
                                if next_ord == arity - 1 and _MatchedFields[F, C, R].is_leaf(rtag):
                                    var r_val = _eval_leaf_memoized[F, C, R, E, X, Memo, memoize](
                                        rnode, rtag, memo, clauses, context
                                    )
                                    values.push(acc^)
                                    var res = _invoke_fast[F, C, R, E, X, i, val_cap](pnode, values, r_val^, clauses, context)
                                    acc = _complete_fast_frame[F, R, Memo, memoize, packed, frame_cap](frames, memo, res^)
                                else:
                                    values.push(acc^)
                                    rebind[_FastFrame](frames.top()).field = UInt8(next_ord + 1)
                                    cur_raw = next_raw
                                    return None
                            else:
                                var res = _invoke_fast[F, C, R, E, X, i, val_cap](pnode, values, acc^, clauses, context)
                                acc = _complete_fast_frame[F, R, Memo, memoize, packed, frame_cap](frames, memo, res^)
                        break
    return Optional(acc^)


@always_inline
def _run_fast[F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType, Memo: Copyable & Deinitable, memoize: Bool](
    root: Node[F], clauses: C, context: X
) raises E -> R:
    """Height-bounded raw-handle fold loop with packed 8B/16B frames, inline unwind, and `acc` register."""
    comptime S = F.Layer[Node[F]]
    comptime max_arity = _max_folded_arity[F, C, R]()
    comptime packed = (not memoize) and S.count <= 8 and max_arity <= 2
    comptime frame_cap = _SMALL_STACK_DEFAULT if max_arity > 0 else 0
    comptime val_cap = _val_inline_cap[R, max_arity]()
    var h = root._height()
    var max_frames = h - 1 if max_arity > 0 else 0
    var max_values = (max_arity - 1) * max_frames if max_arity > 1 else 0
    var frames = _ExactStack[_FrameSlot[packed], frame_cap](max_frames)
    var values = _ExactStack[R, val_cap](max_values)
    var memo = _LazyMemo[R, Memo, memoize]()
    var cur_raw = root._raw_bits()
    while True:
        var acc = _descend_fast[F, C, R, E, X, Memo, memoize, packed, frame_cap](
            cur_raw, frames, memo, clauses, context
        )
        var done = _unwind_fast[F, C, R, E, X, Memo, memoize, packed, frame_cap, val_cap](
            frames, values, acc^, cur_raw, memo, clauses, context
        )
        if done:
            return done.take()


# ----------------------------------------------------------------- the loop

struct _Frame[F: Data](Movable):
    """A value being matched: which value, which step it is at, and where its results start.

    Frames are kept small (32 bytes): a deep value keeps one per level on the
    stack, and their size decides how much of it stays in cache.
    """

    var handle: Pointer[Node[Self.F], ImmUntrackedOrigin]
    """The `Node` inside the subject; an owned value (after `Next`) is on top of the owned stack instead."""
    var base: Int
    """The height of the value stack when the value started."""
    var sub: Int
    """The next element of a list field being evaluated."""
    var pc: Int32
    var ctor: UInt16
    var owned: Bool
    var shared: Bool
    """Whether the value is shared, so its result is remembered under its address."""

    def __init__(out self, handle: Pointer[Node[Self.F], ImmUntrackedOrigin]):
        self.handle = handle
        self.base = 0
        self.sub = 0
        self.pc = 0
        self.ctor = 0
        self.owned = False
        self.shared = False


@always_inline
def _node_of[F: Data](frame: _Frame[F], owned: List[Node[F]]) -> Pointer[Node[F], ImmUntrackedOrigin]:
    """The value a frame matches; an owned value is on top of the owned stack."""
    if frame.owned:
        return Pointer(to=owned.unsafe_get(len(owned) - 1)).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
    return frame.handle


# What a frame's steps produced.
comptime _CHILD = 1   # It needs the child in `child` evaluated first.
comptime _DONE = 2    # Its result is on top of the value stack.
comptime _AGAIN = 3   # It continued with a smaller value (`Next`); step it again.


@always_inline
def _enter[F: Data, C: _ClauseSet, R: Value, rewrite: Bool](mut frame: _Frame[F], owned: List[Node[F]]):
    """Start a frame again at the first step of its constructor's first candidate."""
    comptime S = F.Layer[Node[F]]
    var tag = _node_of(frame, owned)[]._tag()
    frame.sub = 0
    comptime for i in range(S.count):
        if tag == i:
            frame.ctor = UInt16(i)
            frame.pc = Int32(_step_after[Node[F], C, R, rewrite, i, 0, -1]())
            return
    abort("fp.match: no active constructor")


# What starting a value produced, besides the step outcomes.
comptime _KNOWN = 4   # A shared value already matched: its result is on the value stack.


@always_inline
def _start[F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType, Memo: Copyable & Deinitable, memoize: Bool, rewrite: Bool, val_cap: Int](
    mut frame: _Frame[F], mut values: _SmallStack[R, val_cap], memo: _LazyMemo[R, Memo, memoize], mut owned: List[Node[F]], clauses: C, context: X,
    mut child: Pointer[Node[F], ImmUntrackedOrigin]
) raises E -> Int:
    """Start a frame and run its first steps, dispatching on its constructor once.

    A shared value already matched has its result pushed instead. This is
    `_enter` followed by `_advance` with one dispatch instead of two: most values
    complete in their first steps, so the second dispatch would cost every value.
    """
    comptime S = F.Layer[Node[F]]
    comptime if memoize:
        if frame.handle[]._shared():
            var known = memo.lookup(frame.handle[]._address())
            if known:
                values.push(known.take())
                return _KNOWN
            frame.shared = True
    var tag = frame.handle[]._tag()
    frame.base = len(values)
    var outcome = -1
    comptime for i in range(S.count):
        if tag == i:
            frame.ctor = UInt16(i)
            frame.pc = Int32(_step_after[Node[F], C, R, rewrite, i, 0, -1]())
            outcome = _steps[F, C, R, E, X, Memo, memoize, rewrite, i](frame, values, memo, owned, clauses, context, child)
    if outcome < 0:
        abort("fp.match: no active constructor")
    comptime has_next = _any_continuation[C]()
    comptime if has_next:
        if outcome != _AGAIN:
            return outcome
        return _advance[F, C, R, E, X, Memo, memoize, rewrite](frame, values, memo, owned, clauses, context, child)
    else:
        return outcome


@always_inline
def _finish[F: Data, R: Value, Memo: Copyable & Deinitable, memoize: Bool, has_next: Bool, val_cap: Int](
    frame: _Frame[F], values: _SmallStack[R, val_cap], mut memo: _LazyMemo[R, Memo, memoize], mut owned: List[Node[F]], mut pinned: List[Node[F]]
):
    """A frame completed: remember a shared value's result and release an owned value."""
    comptime if memoize:
        if frame.shared:
            memo.store(frame.handle[]._address(), values.unsafe_get(len(values) - 1))
            # While inside an ancestor's owned `Next` subtree, pin any cached
            # cell until the match ends so dropping `owned` cannot free and
            # reuse its address for a different ephemeral `Next` node (ABA).
            comptime if has_next:
                if len(owned) > (1 if frame.owned else 0):
                    pinned.append(frame.handle[].copy())
    if frame.owned:
        _ = owned.pop()


def _continue_with[
    F: Data, C: _ClauseSet, R: Value, Memo: Copyable & Deinitable, memoize: Bool, rewrite: Bool, val_cap: Int
](
    mut frame: _Frame[F],
    var target: Node[F],
    mut values: _SmallStack[R, val_cap],
    memo: _LazyMemo[R, Memo, memoize],
    mut owned: List[Node[F]],
) -> Bool:
    """`Next`: continue with a smaller value; returns True when `memo` already holds `target`'s result.

    `frame.shared` and `frame.handle` are preserved so the original shared node
    still records its final result in `_finish` once this continuation completes.
    """
    if target._height() >= _node_of(frame, owned)[]._height():
        abort("fp.match: Next must continue with a smaller value")
    values.shrink(frame.base)
    comptime if memoize:
        if target._shared():
            var known = memo.lookup(target._address())
            if known:
                values.push(known.take())
                return True
    if frame.owned:
        owned[len(owned) - 1] = target^
    else:
        owned.append(target^)
        frame.owned = True
    _enter[F, C, R, rewrite](frame, owned)
    return False


def _call_candidate[F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType, rewrite: Bool, i: Int, t: Int, j: Int, val_cap: Int](
    frame: _Frame[F], mut values: _SmallStack[R, val_cap], owned: List[Node[F]], clauses: C, context: X
) raises E -> C.Sig[j].Out:
    """Call candidate `t`, clause `j`, with its argument; its evaluated fields are on the value stack."""
    comptime Stored = F.Layer[Node[F]].Case[i]
    comptime A = C.Sig[j].First
    comptime keep = _guarded[C, j]()
    var node = _node_of(frame, owned)
    ref stored = node[]._get[i]()
    comptime if A == Node[F]:
        comptime if not keep:
            values.shrink(frame.base)
        return _invoke[C, j, E](clauses, rebind[A](node[]), context)
    elif A == Stored and not _takes[Node[F], C, R, rewrite, i, t]():
        comptime if not keep:
            values.shrink(frame.base)
        return _invoke[C, j, E](clauses, rebind[A](stored), context)
    else:
        var argument = _argument[Node[F], C, R, rewrite, i, t, A, keep](rebind[Stored](stored), values, frame.base)
        return _invoke[C, j, E](clauses, rebind[A](argument), context)


def _invoke[C: _ClauseSet, j: Int, E: Value, X: AnyType](clauses: C, arg: C.Sig[j].First, context: X) raises E -> C.Sig[j].Out:
    """Call clause `j`, passing the context when the clause takes it."""
    comptime if C.Sig[j].arity == 2:
        return _call[C, j, E](clauses, arg, rebind[C.Sig[j].Second](context))
    else:
        return _call[C, j, E](clauses, arg)


@always_inline
def _steps[
    F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType, Memo: Copyable & Deinitable, memoize: Bool, rewrite: Bool, i: Int, val_cap: Int
](
    mut frame: _Frame[F], mut values: _SmallStack[R, val_cap], memo: _LazyMemo[R, Memo, memoize], mut owned: List[Node[F]], clauses: C, context: X,
    mut child: Pointer[Node[F], ImmUntrackedOrigin]
) raises E -> Int:
    """Run the steps of a frame holding constructor `i` until it needs a child, completes or continues.

    Steps are numbered in the order they run, so after one step sets the next,
    the following checks in the same pass reach it.
    """
    comptime S = F.Layer[Node[F]]
    comptime Stored = S.Case[i]
    comptime In = reflect[Stored].field_types()
    comptime fields = reflect[Stored].field_count()
    comptime count = _candidates[Node[F], C, rewrite, i]()
    var node = _node_of(frame, owned)
    ref stored = node[]._get[i]()
    while True:
        comptime for t in range(count):
            comptime for f in range(fields):
                comptime if _new_at[Node[F], C, R, rewrite, i, t, f]():
                    if Int(frame.pc) == t * (fields + 1) + f:
                        comptime shape = _shape[F, In[f]]()
                        comptime then = _step_after[Node[F], C, R, rewrite, i, t, f]()
                        comptime if shape == _ONE:
                            frame.pc = Int32(then)
                            child = Pointer(to=rebind[Node[F]](reflect[Stored].field_ref[f](stored))).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
                            return _CHILD
                        elif shape == _MANY:
                            ref items = rebind[List[Node[F]]](reflect[Stored].field_ref[f](stored))
                            if frame.sub < len(items):
                                child = Pointer(to=items.unsafe_get(frame.sub)).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
                                frame.sub += 1
                                return _CHILD
                            frame.sub = 0
                            frame.pc = Int32(then)
                        elif shape == _MAYBE:
                            frame.pc = Int32(then)
                            ref item = rebind[Optional[Node[F]]](reflect[Stored].field_ref[f](stored))
                            if item:
                                child = Pointer(to=item.unsafe_value()).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
                                return _CHILD
                        else:
                            comptime N = _array_len[Node[F], In[f]]()
                            ref fixed = rebind[Array[Node[F], N]](reflect[Stored].field_ref[f](stored))
                            if frame.sub < N:
                                child = Pointer(to=fixed[frame.sub]).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
                                frame.sub += 1
                                return _CHILD
                            frame.sub = 0
                            frame.pc = Int32(then)
            if Int(frame.pc) == t * (fields + 1) + fields:
                comptime j = _candidate[Node[F], C, rewrite, i, t]()
                comptime if j == C.count:
                    # Rewrite: no clause applied; rebuild from the rewritten children.
                    var rebuilt = _argument[Node[F], C, R, rewrite, i, t, Stored, False](rebind[Stored](stored), values, frame.base)
                    if _unchanged[F, Stored](rebuilt, rebind[Stored](stored)):
                        var same = node[].copy()
                        values.push(rebind_var[R](same^))
                    else:
                        values.push(rebind_var[R](Node[F](rebind_var[downcast[Stored, Value]](rebuilt^))))
                    return _DONE
                else:
                    comptime O = C.Sig[j].Out
                    var out = _call_candidate[F, C, R, E, X, rewrite, i, t, j](frame, values, owned, clauses, context)
                    comptime if conforms_to(O, _Declinable):
                        var guarded = rebind_var[downcast[O, _Declinable]](out^)
                        if not guarded.accepted():
                            comptime if t + 1 < count:
                                frame.pc = Int32(_step_after[Node[F], C, R, rewrite, i, t + 1, -1]())
                            else:
                                abort("fp.match: no clause applies")
                        else:
                            # The argument held copies; release the frame's results.
                            values.shrink(frame.base)
                            var inner = guarded^.take()
                            comptime if conforms_to(_Inner[O], _Continuation):
                                if _continue_with[F, C, R, Memo, memoize, rewrite](
                                    frame, rebind_var[Next[Node[F]]](inner^).node, values, memo, owned
                                ):
                                    return _DONE
                                return _AGAIN
                            else:
                                values.push(rebind_var[R](inner^))
                                return _DONE
                    elif conforms_to(O, _Continuation):
                        if _continue_with[F, C, R, Memo, memoize, rewrite](
                            frame, rebind_var[Next[Node[F]]](out^).node, values, memo, owned
                        ):
                            return _DONE
                        return _AGAIN
                    else:
                        values.push(rebind_var[R](out^))
                        return _DONE


@always_inline
def _advance[
    F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType, Memo: Copyable & Deinitable, memoize: Bool, rewrite: Bool, val_cap: Int
](
    mut frame: _Frame[F], mut values: _SmallStack[R, val_cap], memo: _LazyMemo[R, Memo, memoize], mut owned: List[Node[F]], clauses: C, context: X,
    mut child: Pointer[Node[F], ImmUntrackedOrigin]
) raises E -> Int:
    """Step a frame until it needs a child or completes; `Next` may change its constructor."""
    comptime S = F.Layer[Node[F]]
    comptime has_next = _any_continuation[C]()
    while True:
        var outcome = _AGAIN
        comptime for i in range(S.count):
            comptime if has_next:
                if Int(frame.ctor) == i:
                    outcome = _steps[F, C, R, E, X, Memo, memoize, rewrite, i](frame, values, memo, owned, clauses, context, child)
            else:
                comptime if _can_suspend[Node[F], C, R, rewrite, i]():
                    if Int(frame.ctor) == i:
                        outcome = _steps[F, C, R, E, X, Memo, memoize, rewrite, i](frame, values, memo, owned, clauses, context, child)
        if outcome != _AGAIN:
            return outcome
        comptime if not has_next:
            abort("fp.match: unreachable continuation")


def _run_general[F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType, Memo: Copyable & Deinitable, memoize: Bool, rewrite: Bool](
    root: Node[F], clauses: C, context: X
) raises E -> R:
    """General iterative matching loop handling guards, `Next`, `List`/`Optional` folds, and `rewrite`."""
    comptime has_next = _any_continuation[C]()
    comptime frame_cap = _small_inline_cap[_Frame[F], _SMALL_STACK_DEFAULT]()
    comptime val_cap = _small_inline_cap[R, _SMALL_STACK_DEFAULT]()
    var frames = _SmallStack[_Frame[F], frame_cap]()
    var values = _SmallStack[R, val_cap]()
    var owned = List[Node[F]]()
    var pinned = List[Node[F]]()
    var memo = _LazyMemo[R, Memo, memoize]()
    var child = Pointer(to=root).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
    while True:
        # Descend from `child` until a value completes in place.
        while True:
            var sub = _Frame[F](child)
            var outcome = _start[F, C, R, E, X, Memo, memoize, rewrite](sub, values, memo, owned, clauses, context, child)
            if outcome == _KNOWN:
                break
            if outcome == _DONE:
                _finish[F, R, Memo, memoize, has_next](sub, values, memo, owned, pinned)
                break
            frames.push(sub^)
        # Continue the frames above it until one needs another child.
        while True:
            if not frames:
                return values.pop()
            if _advance[F, C, R, E, X, Memo, memoize, rewrite](frames.top(), values, memo, owned, clauses, context, child) == _CHILD:
                break
            var frame = frames.pop()
            _finish[F, R, Memo, memoize, has_next](frame, values, memo, owned, pinned)


@always_inline
def _run[F: Data, C: _ClauseSet, R: Value, E: Value, X: AnyType, rewrite: Bool](root: Node[F], clauses: C, context: X) raises E -> R:
    """Match `root` with `clauses` in one loop, specializing on compile-time invariants and `MAY_SHARE`."""
    comptime memoize = conforms_to(R, Copyable)
    comptime Memo = downcast[R, Copyable & Deinitable] if memoize else _NoMemo
    comptime if _fast_fold_eligible[F, C, R, rewrite]():
        comptime if memoize:
            if not root._may_share():
                return _run_fast[F, C, R, E, X, _NoMemo, False](root, clauses, context)
            return _run_fast[F, C, R, E, X, Memo, True](root, clauses, context)
        else:
            return _run_fast[F, C, R, E, X, _NoMemo, False](root, clauses, context)
    comptime if memoize and not _any_continuation[C]():
        if not root._may_share():
            return _run_general[F, C, R, E, X, _NoMemo, False, rewrite](root, clauses, context)
        return _run_general[F, C, R, E, X, Memo, True, rewrite](root, clauses, context)
    return _run_general[F, C, R, E, X, Memo, memoize, rewrite](root, clauses, context)
