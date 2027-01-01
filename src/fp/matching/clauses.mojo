"""What a clause returns: a value, `Next` to continue with a smaller value, or a guarded result."""
from fp.adt.data import Value
from fp._internal.errors import _CommonError, _ErrorCompatible, _NativeError, _forward, _forward_owned


trait _Continuation:
    """A clause result that continues the match with another value."""
    pass


trait _Declinable:
    """A clause result that may decline, letting the next clause try."""
    comptime Payload: Value

    def accepted(self) -> Bool:
        ...

    def take(deinit self) -> Self.Payload:
        ...


trait _MoveDeclinable:
    """A consuming clause result that either produces a `Payload` or returns the declined `Arg`."""
    comptime Arg: Value
    comptime Payload: Value

    def accepted(self) -> Bool:
        ...

    def take(deinit self) -> Self.Payload:
        ...

    def take_declined(deinit self) -> Self.Arg:
        ...


@fieldwise_init
struct Next[N: ImplicitlyCopyable & Deinitable](Movable, _Continuation):
    """The result of the matched value is the result of matching `node` instead.

    `node` must be smaller than the matched value: a sub-value, or any value of
    smaller height. Continuing with a value that is not smaller aborts, so a
    chain of `Next` steps always ends.

    Examples:
        ```mojo
        def evaluate(e: E) -> Int:
            return fp.match(e,
                lambda (n: Num) -> Int: n.value,
                lambda (a: Add[Int]) -> Int: a.left + a.right,
                lambda (m: Mul[Int]) -> Int: m.left * m.right,
                lambda (c: If[Int, E]) -> Next[E]: Next(c.then if c.cond != 0 else c.other))
        ```

    See also:
        `docs/examples/expression.mojo`

    Parameters:
        N: The value type, `Node[F]` for the data type being matched.
    """

    var node: Self.N
    """The value to match next."""


struct Guarded[O: Value](Movable, _Declinable):
    """The result of a `when` clause: a value when its guard held, nothing otherwise.

    Examples:
        ```mojo
        return fp.match(s,
            fp.when[lambda (r: Rect): r.width == r.height, lambda (r: Rect) -> String: "a square"],
            lambda (r: Rect) -> String: "a rectangle",
            lambda (c: Circle) -> String: "a circle",
            lambda (s: S) -> String: "something else")
        ```

    See also:
        `docs/examples/shapes.mojo`

    Parameters:
        O: The clause's result type, or `Next`.
    """

    comptime Payload = Self.O
    var _value: Optional[Self.O]

    def __init__(out self):
        """The guard did not hold."""
        self._value = None

    def __init__(out self, var value: Self.O):
        """The guard held and the clause produced `value`.

        Args:
            value: The clause's result.
        """
        self._value = Optional(value^)

    def accepted(self) -> Bool:
        """Whether the guard held.

        Returns:
            True when the clause applied and produced a result.
        """
        return Bool(self._value)

    def take(deinit self) -> Self.O:
        """The clause's result; the guard must have held.

        Returns:
            The result the clause produced.
        """
        return self._value.take()


struct GuardedMove[A: Value, O: Value](Movable, _MoveDeclinable):
    """The result of a `when_owned` clause: either a produced `O` or the declined owned `A`.

    Used by consuming `fp.rewrite` on uniquely-owned `OwnedNode[F]` trees so
    that declining guards hand move-only constructors back to the engine without
    copying.

    Parameters:
        A: The constructor type handed in (and returned on decline).
        O: The clause's result type when accepted.
    """

    comptime Arg = Self.A
    comptime Payload = Self.O
    var _ok: Optional[Self.O]
    var _declined: Optional[Self.A]

    def __init__(out self, var value: Self.O):
        """The guard held and the clause produced `value`.

        Args:
            value: The clause's result, moved in.
        """
        self._ok = Optional(value^)
        self._declined = None

    def __init__(out self, *, var declined: Self.A):
        """The guard did not hold; return the untouched constructor `declined`.

        Args:
            declined: The original constructor, moved back.
        """
        self._ok = None
        self._declined = Optional(declined^)

    def accepted(self) -> Bool:
        """Whether the guard held.

        Returns:
            True when the clause applied and produced a result.
        """
        return Bool(self._ok)

    def take(deinit self) -> Self.O:
        """Consume this result and return the produced value; the guard must have held.

        Returns:
            The clause's result.
        """
        return self._ok.take()

    def take_declined(deinit self) -> Self.A:
        """Consume this result and recover the untouched argument; the guard must have declined.

        Returns:
            The declined constructor, moved back out.
        """
        return self._declined.take()


def when[A: AnyType, O: Value, EG: AnyType, EB: AnyType, //,
         `guard`: def(A) raises EG thin -> Bool, clause: def(A) raises EB thin -> O](
    a: A
) raises _CommonError[_NativeError[EG], _NativeError[EB]] -> Guarded[O]:
    """A clause that applies only when `guard` holds for the same argument.

    When the guard returns False the match tries the next clause for the same
    constructor, so a constructor still needs a clause that cannot decline.
    Literal and nested patterns are written as guards: `e.left == Literal(0)`.

    Examples:
        ```mojo
        return fp.match(s,
            fp.when[lambda (r: Rect): r.width == r.height, lambda (r: Rect) -> String: "a square"],
            lambda (r: Rect) -> String: "a rectangle",
            lambda (c: Circle) -> String: "a circle",
            lambda (s: S) -> String: "something else")
        ```

    See also:
        `docs/examples/shapes.mojo`

    Parameters:
        A: The clause's parameter type: a constructor of the matched data type.
        O: The clause's result type, or `Next`.
        EG: The guard's error type, `Never` for a pure guard.
        EB: The clause's error type, `Never` for a pure clause.
        guard: Decides whether the clause applies.
        clause: The clause to apply.

    Args:
        a: The constructor being matched.

    Returns:
        The clause's result, or nothing when the guard does not hold.

    Raises:
        The guard's or the clause's error, unchanged; both must raise one type or `Never`.
    """
    comptime E = _CommonError[_NativeError[EG], _NativeError[EB]]
    comptime assert _ErrorCompatible[E, _NativeError[EB]], "when: the guard and the clause raise different error types"
    if not _forward[E](`guard`, a):
        return Guarded[O]()
    return Guarded[O](_forward[E](clause, a))


def when[A: AnyType, B: AnyType, O: Value, EG: AnyType, EB: AnyType, //,
         `guard`: def(A, B) raises EG thin -> Bool, clause: def(A, B) raises EB thin -> O](
    a: A, b: B
) raises _CommonError[_NativeError[EG], _NativeError[EB]] -> Guarded[O]:
    """A guarded clause with two parameters: a constructor and the context, or two subjects.

    Parameters:
        A: The first parameter type.
        B: The second parameter type.
        O: The clause's result type, or `Next`.
        EG: The guard's error type, `Never` for a pure guard.
        EB: The clause's error type, `Never` for a pure clause.
        guard: Decides whether the clause applies.
        clause: The clause to apply.

    Args:
        a: The first argument.
        b: The second argument.

    Returns:
        The clause's result, or nothing when the guard does not hold.

    Raises:
        The guard's or the clause's error, unchanged; both must raise one type or `Never`.
    """
    comptime E = _CommonError[_NativeError[EG], _NativeError[EB]]
    comptime assert _ErrorCompatible[E, _NativeError[EB]], "when: the guard and the clause raise different error types"
    if not _forward[E](`guard`, a, b):
        return Guarded[O]()
    return Guarded[O](_forward[E](clause, a, b))


def when[A: AnyType, B: AnyType, C: AnyType, O: Value, EG: AnyType, EB: AnyType, //,
         `guard`: def(A, B, C) raises EG thin -> Bool, clause: def(A, B, C) raises EB thin -> O](
    a: A, b: B, c: C
) raises _CommonError[_NativeError[EG], _NativeError[EB]] -> Guarded[O]:
    """A guarded clause with three parameters, for three subjects.

    Parameters:
        A: The first parameter type.
        B: The second parameter type.
        C: The third parameter type.
        O: The clause's result type.
        EG: The guard's error type, `Never` for a pure guard.
        EB: The clause's error type, `Never` for a pure clause.
        guard: Decides whether the clause applies.
        clause: The clause to apply.

    Args:
        a: The first argument.
        b: The second argument.
        c: The third argument.

    Returns:
        The clause's result, or nothing when the guard does not hold.

    Raises:
        The guard's or the clause's error, unchanged; both must raise one type or `Never`.
    """
    comptime E = _CommonError[_NativeError[EG], _NativeError[EB]]
    comptime assert _ErrorCompatible[E, _NativeError[EB]], "when: the guard and the clause raise different error types"
    if not _forward[E](`guard`, a, b, c):
        return Guarded[O]()
    return Guarded[O](_forward[E](clause, a, b, c))


def when_owned[A: Value, O: Value, EG: AnyType, EB: AnyType, //,
               `guard`: def(A) raises EG thin -> Bool, clause: def(var A) raises EB thin -> O](
    var a: A
) raises _CommonError[_NativeError[EG], _NativeError[EB]] -> GuardedMove[A, O]:
    """A guarded consuming clause for `fp.rewrite` on uniquely-owned `OwnedNode[F]` trees.

    `guard` borrows `a` immutably; when it returns `True`, `clause` consumes `a^`
    and produces the replacement. When `guard` returns `False`, `a^` is returned
    untouched inside `GuardedMove` so the next rewrite rule or fallback rebuild
    can use it without copying.

    Parameters:
        A: The constructor type being rewritten.
        O: The clause's result type (`OwnedNode[F]`).
        EG: The guard's error type, `Never` for a pure guard.
        EB: The clause's error type, `Never` for a pure clause.
        guard: Decides whether the clause applies (by immutable borrow).
        clause: Consumes the constructor when `guard` holds.

    Args:
        a: The constructor being rewritten, moved in.

    Returns:
        `GuardedMove[A, O]` holding either the rewritten result or the untouched `a`.

    Raises:
        The guard's or the clause's error, unchanged; both must raise one type or `Never`.
    """
    comptime E = _CommonError[_NativeError[EG], _NativeError[EB]]
    comptime assert _ErrorCompatible[E, _NativeError[EB]], "when_owned: the guard and the clause raise different error types"
    if not _forward[E](`guard`, a):
        return GuardedMove[A, O](declined=a^)
    return GuardedMove[A, O](_forward_owned[E](clause, a^))
