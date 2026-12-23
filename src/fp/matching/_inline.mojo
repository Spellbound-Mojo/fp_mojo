"""Matching without recursion: one value that is not a `Node`, or several values together.

A subject is one of:

- a `Node`: a clause parameter is one of its constructors as stored, or the
  whole `Node` type;
- a value stored in place (`Choice`, `Result`, `ControlFlow`): a constructor of
  its data type, or the whole type;
- an `Optional[T]`: `T` for a present value, `NoneType` for an absent one, or
  the whole `Optional[T]`;
- any other value: its own type.

A context is passed as it is. The clauses are tried in order and the first whose
parameters all apply, and whose guard holds, is called. Nothing recurses, so the
clause arguments are references into the subjects.
"""
from std.builtin.rebind import rebind_var, downcast
from std.os import abort
from fp.adt.protocols import SumView, Value
from fp.adt.data import _NodeType, _ChoiceType, _index
from fp.matching.clauses import _Continuation, _Declinable
from fp.matching._engine import _ClauseSet, _Absent, _Inner, _call, _name, _guarded
from fp._internal.errors import _ErrorCompatible


struct _Context[X: AnyType](ImplicitlyCopyable, _ContextType):
    """A context among the subjects: passed to the clauses as it is, never matched."""

    comptime Of: AnyType = Self.X
    var value: Pointer[Self.X, ImmUntrackedOrigin]

    def __init__(out self, ref value: Self.X):
        self.value = Pointer(to=value).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()


trait _ContextType:
    comptime Of: AnyType


# ----------------------------------------------------------------- subject kinds

enum _SubjectKind:
    case plain
    case sum
    case optional
    case context


# A selection describes a parameter at compile time. Only .one carries
# a tag, so an invalid parameter can never double as a constructor index.
union _Selection:
    case whole()
    case one(Int)
    case invalid()


# Optional tags belong to this matcher, independent of native layout.
comptime _PRESENT = 0
comptime _EMPTY = 1


def _is_optional[S: AnyType]() -> Bool:
    # A generic function cannot name `Optional`'s element type, so the type is
    # recognized by name; the element type comes from the clause that takes it.
    return reflect[S].name().startswith("std.collections.optional.Optional[")


def _kind[S: AnyType]() -> _SubjectKind:
    # Nodes and inline choices use the same SumView protocol here.
    # Only _expected needs to distinguish them for diagnostics.
    comptime if conforms_to(S, SumView):
        return .sum
    elif conforms_to(S, _ContextType):
        return .context
    elif _is_optional[S]():
        return .optional
    return .plain


def _cases[S: AnyType]() -> Int:
    """How many cases a subject of type `S` distinguishes."""
    comptime match _kind[S]():
        case .sum:
            return downcast[S, SumView].Cases.count
        case .optional:
            return 2
        case .plain | .context:
            return 1


def _selects[S: AnyType, A: AnyType]() -> _Selection:
    """Classify the borrow a clause parameter requests at compile time."""
    comptime kind = _kind[S]()
    comptime if kind == .context:
        comptime if A == downcast[S, _ContextType].Of:
            return .whole()
    elif S == Optional[NoneType]:
        # The present and empty cases would both bind NoneType.
        return .invalid()
    elif A == S:
        return .whole()
    elif kind == .sum:
        comptime k = _index[downcast[S, SumView].Cases, A]()
        comptime if k >= 0:
            return .one(k)
    elif kind == .optional:
        comptime if A == NoneType:
            return .one(_EMPTY)
        elif S == Optional[A]:
            return .one(_PRESENT)
    return .invalid()


def _accepts[S: AnyType, A: AnyType]() -> Bool:
    comptime match _selects[S, A]():
        case .invalid():
            return False
        case .whole() | .one(_):
            return True


def _expected[S: AnyType]() -> String:
    """The parameter types a subject of type `S` accepts, for a diagnostic."""
    comptime match _kind[S]():
        case .sum:
            comptime if conforms_to(S, _NodeType):
                return "a constructor as stored, or the whole Node type"
            elif conforms_to(S, _ChoiceType):
                return "a constructor of its data type, or its whole type"
            return "a constructor of its sum type, or its whole type"
        case .optional:
            return "the type of a present value, NoneType for an absent one, or the whole Optional"
        case .context:
            return "the context's type"
        case .plain:
            return "the subject's type"


@always_inline
def _hits[S: AnyType, A: AnyType](index: Int) -> Bool:
    """Use the same test for compile-time coverage and the live subject tag."""
    comptime match _selects[S, A]():
        case .whole():
            return True
        case .one(k):
            return k == index
        case .invalid():
            return False


@always_inline
def _subject_tag[S: AnyType](subject: S) -> Int:
    """Read a subject's active tag once before inline clause dispatch."""
    comptime match _kind[S]():
        case .sum:
            return rebind[downcast[S, SumView]](subject).tag()
        case .optional:
            return _PRESENT if Bool(rebind[downcast[S, Boolable]](subject)) else _EMPTY
        case _:
            return 0


@always_inline
def _view[S: AnyType, A: AnyType](subject: S, none: Pointer[NoneType, ImmUntrackedOrigin]) -> Pointer[A, ImmUntrackedOrigin]:
    """Borrow the subject or the selected payload for an admitted clause."""
    comptime match _selects[S, A]():
        case .whole():
            comptime if _kind[S]() == .context:
                return rebind[Pointer[A, ImmUntrackedOrigin]](rebind[_Context[A]](subject).value)
            else:
                return Pointer(to=rebind[A](subject)).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
        case .one(k):
            comptime if _kind[S]() == .sum:
                ref stored = rebind[downcast[S, SumView]](subject).get[k]()
                return Pointer(to=rebind[A](stored)).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
            elif k == _PRESENT:
                ref present = rebind[Optional[A]](subject).unsafe_value()
                return Pointer(to=present).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
            else:
                return rebind[Pointer[A, ImmUntrackedOrigin]](none)
        case .invalid():
            comptime assert False, "fp.match: invalid parameter reached inline dispatch"


def _case_name[S: AnyType, index: Int]() -> String:
    comptime kind = _kind[S]()
    comptime if kind == .sum:
        return String(reflect[downcast[S, SumView].Cases.Case[index]].base_name())
    elif kind == .optional:
        return "a present value" if index == _PRESENT else "None"
    return _name[S]()


def _single_case_name[S: AnyType, index: Int]() -> String:
    """A case of a single subject, for a diagnostic."""
    comptime kind = _kind[S]()
    comptime if kind == .sum:
        return "constructor " + _case_name[S, index]()
    elif kind == .optional:
        return _case_name[S, index]()
    return "the subject"


# ----------------------------------------------------------------- admission

def _subjects[S1: AnyType, S2: AnyType]() -> Int:
    """How many subjects are matched: the first, and the others that are not a context or absent."""
    var count = 1
    comptime if not (S1 == _Absent) and _kind[S1]() != .context:
        count += 1
    comptime if not (S2 == _Absent) and _kind[S2]() != .context:
        count += 1
    return count


def _position[S: AnyType, p: Int, count: Int]() -> String:
    """Which subject parameter `p` belongs to, for a diagnostic."""
    comptime if _kind[S]() == .context:
        return "the context, of type " + _name[downcast[S, _ContextType].Of]()
    elif count == 1:
        return "the subject, of type " + _name[S]()
    return ("the first" if p == 0 else "the second" if p == 1 else "the third") + " subject, of type " + _name[S]()


@always_inline
def _covers[C: _ClauseSet, S0: AnyType, S1: AnyType, S2: AnyType, j: Int](
    i0: Int, i1: Int, i2: Int
) -> Bool:
    comptime T = C.Sig[j]
    return _hits[S0, T.First](i0) and _hits[S1, T.Second](i1) and _hits[S2, T.Third](i2)


def _settled[C: _ClauseSet, S0: AnyType, S1: AnyType, S2: AnyType, before: Int, i0: Int, i1: Int, i2: Int]() -> Bool:
    """Whether a clause before `before` that cannot decline covers the combination."""
    comptime for j in range(before):
        comptime if not _guarded[C, j]() and _covers[C, S0, S1, S2, j](i0, i1, i2):
            return True
    return False


def _reachable[C: _ClauseSet, S0: AnyType, S1: AnyType, S2: AnyType, j: Int]() -> Bool:
    comptime for i0 in range(_cases[S0]()):
        comptime for i1 in range(_cases[S1]()):
            comptime for i2 in range(_cases[S2]()):
                comptime if _covers[C, S0, S1, S2, j](i0, i1, i2) and not _settled[C, S0, S1, S2, j, i0, i1, i2]():
                    return True
    return False


def _uncovered[S0: AnyType, S1: AnyType, S2: AnyType, i0: Int, i1: Int, i2: Int]() -> String:
    """The diagnostic for a combination of cases that no clause covers."""
    comptime if _subjects[S1, S2]() == 1:
        return "fp.match: " + _single_case_name[S0, i0]() + " has no clause that cannot decline"
    var names = _case_name[S0, i0]()
    comptime if _kind[S1]() != .context:
        names += ", " + _case_name[S1, i1]()
    comptime if not (S2 == _Absent) and _kind[S2]() != .context:
        names += ", " + _case_name[S2, i2]()
    return "fp.match: no clause that cannot decline covers (" + names + ")"


def _accepted[C: _ClauseSet, S0: AnyType, S1: AnyType, S2: AnyType, j: Int]() -> Bool:
    comptime T = C.Sig[j]
    return _accepts[S0, T.First]() and _accepts[S1, T.Second]() and _accepts[S2, T.Third]()


def _all_accepted[C: _ClauseSet, S0: AnyType, S1: AnyType, S2: AnyType]() -> Bool:
    comptime for j in range(C.count):
        comptime if not _accepted[C, S0, S1, S2, j]():
            return False
    return True


def _admit_inline[C: _ClauseSet, R: Value, E: Value, S0: AnyType, S1: AnyType, S2: AnyType]() -> Bool:
    """The compile-time rules of a match without recursion; each failure names the clause or case.

    The compiler reports the last constraint that fails, so a rule that depends
    on an earlier one is checked only once the earlier one holds.
    """
    comptime count = _subjects[S1, S2]()
    # The result type is `_NoResult` only when every clause returns `Next`,
    # which the rule for `Next` below reports.
    comptime for j in range(C.count):
        comptime T = C.Sig[j]
        comptime assert _accepts[S0, T.First](), (
            "fp.match: clause " + String(j) + " takes " + _name[T.First]() + " for " + _position[S0, 0, count]()
            + "; it takes " + _expected[S0]())
        comptime if _kind[S1]() == .context:
            comptime assert _accepts[S1, T.Second](), (
                "fp.match: clause " + String(j) + " takes " + _name[T.Second]() + " as its second parameter; the context is "
                + _name[downcast[S1, _ContextType].Of]())
        else:
            comptime assert _accepts[S1, T.Second](), (
                "fp.match: clause " + String(j) + " takes " + _name[T.Second]() + " for " + _position[S1, 1, count]()
                + "; it takes " + _expected[S1]())
        comptime assert _accepts[S2, T.Third](), (
            "fp.match: clause " + String(j) + " takes " + _name[T.Third]() + " for " + _position[S2, 2, count]()
            + "; it takes " + _expected[S2]())
        comptime if _accepted[C, S0, S1, S2, j]():
            comptime V = _Inner[T.Out]
            comptime assert not conforms_to(V, _Continuation), (
                "fp.match: clause " + String(j) + " returns Next; Next continues with a smaller Node, "
                + ("and the subject is not a Node" if count == 1 else "and is not available with several subjects"))
            comptime assert V == R or conforms_to(V, _Continuation), (
                "fp.match: clause " + String(j) + " returns " + _name[V]() + "; every clause returns " + _name[R]())
            comptime assert _ErrorCompatible[E, T.Err], (
                "fp.match: clause " + String(j) + " raises a different error type from an earlier clause; every clause raises one error type or none")
            comptime if _all_accepted[C, S0, S1, S2]():
                comptime assert _reachable[C, S0, S1, S2, j](), (
                    "fp.match: clause " + String(j) + " is never selected: earlier clauses that cannot decline cover every case it applies to")
    comptime if _all_accepted[C, S0, S1, S2]():
        comptime for i0 in range(_cases[S0]()):
            comptime for i1 in range(_cases[S1]()):
                comptime for i2 in range(_cases[S2]()):
                    comptime assert _settled[C, S0, S1, S2, C.count, i0, i1, i2](), _uncovered[S0, S1, S2, i0, i1, i2]()
    return True


def _guaranteed[C: _ClauseSet, S0: AnyType, S1: AnyType, S2: AnyType, j: Int]() -> Bool:
    """Whether every case combination not settled before clause `j` is covered by clause `j`."""
    comptime for i0 in range(_cases[S0]()):
        comptime for i1 in range(_cases[S1]()):
            comptime for i2 in range(_cases[S2]()):
                comptime if not _settled[C, S0, S1, S2, j, i0, i1, i2]():
                    comptime if not _covers[C, S0, S1, S2, j](i0, i1, i2):
                        return False
    return True


# ----------------------------------------------------------------- running

@always_inline
def _call_on[C: _ClauseSet, j: Int, E: Value, S0: AnyType, S1: AnyType, S2: AnyType](
    clauses: C, a: S0, b: S1, c: S2
) raises E -> C.Sig[j].Out:
    """Call clause `j` with its view of each subject."""
    comptime T = C.Sig[j]
    var none = NoneType()
    var absent = Pointer(to=none).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
    comptime if T.arity == 1:
        return _call[C, j, E](clauses, _view[S0, T.First](a, absent)[])
    elif T.arity == 2:
        return _call[C, j, E](clauses, _view[S0, T.First](a, absent)[], _view[S1, T.Second](b, absent)[])
    else:
        return _call[C, j, E](
            clauses, _view[S0, T.First](a, absent)[], _view[S1, T.Second](b, absent)[], _view[S2, T.Third](c, absent)[])


@always_inline
def _run_inline[C: _ClauseSet, R: Value, E: Value, S0: AnyType, S1: AnyType, S2: AnyType](
    a: S0, b: S1, c: S2, clauses: C
) raises E -> R:
    """Call the first clause that applies to every subject and does not decline."""
    var tag0 = _subject_tag(a)
    var tag1 = _subject_tag(b)
    var tag2 = _subject_tag(c)
    comptime for j in range(C.count):
        comptime T = C.Sig[j]
        comptime guaranteed = _guaranteed[C, S0, S1, S2, j]()
        if guaranteed or _covers[C, S0, S1, S2, j](tag0, tag1, tag2):
            var out = _call_on[C, j, E](clauses, a, b, c)
            comptime if conforms_to(T.Out, _Declinable):
                var guarded = rebind_var[downcast[T.Out, _Declinable]](out^)
                if guarded.accepted():
                    return rebind_var[R](guarded^.take())
            else:
                return rebind_var[R](out^)
    abort("fp.match: no clause applies")
