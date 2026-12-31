"""Lazy adapters and terminal operations that the standard library does not provide.

A source is a native iterator or an owned collection (`IterableOwned`), which is
consumed. Lazy callbacks do not raise; `Result` is an ordinary element.
Standard `chain`, `zip`, `take` and the like stay in `std.iter` and
`std.itertools`.
"""

from fp.callables.products import _OptionalCell
from fp.callables._views import _UnaryViewable, _BorrowViewable, _BinaryViewable
from fp.callables._receiver import _SharedBinaryRef
from fp.algebra.instances import _OptionalElement
from fp.callables._scan import _Carry
from ._callbacks import _snapshot_step
from fp.callables._predicates import _filter_decision
from std.iter import Iterator, IterableOwned, iter
from std.builtin.rebind import downcast, rebind_var
from fp.iteration.consumers import Fold
from fp.iteration._accumulation import _BoolLive
from fp.callables.native import _NativeBorrowMut
from fp.iteration._advance import _next_fused, _Source, _source, _Remaining, _remaining_count, _selected_count
from fp.iteration._terminal import _drive as _drive_source, _Push, _Resumable, _resume_next, _find, _quantify, _collect_list
from fp.iteration._callbacks import _predicate_plain, _predicate_raising, _predicate_thin, _LazyUnary, _LazyStep, _apply_lazy_unary, _apply_lazy_step, _LazyPredicate, _apply_lazy_predicate
from fp.callables.protocols import UnaryContract, BinaryContract
from fp.callables.invoke import RepeatableUnary, RepeatableBinary, RepeatableBorrow
from fp.callables.protocols import BorrowCallable, BorrowCallContract
from fp.iteration._callbacks import _predicate_callable, _predicate_repeated


@inline(.always)
def _drive_stage[
    T: Movable & Deinitable, I: Iterator, F: Movable & Deinitable,
    E: AnyType, Forward: def(mut F, var T) raises E -> Bool, resume: Bool, selecting: Bool = False,
](
    mut function: _OptionalCell[F], mut source: I, mut done: Bool, mut forward: Forward
) raises E -> Bool:
    if done:
        return True
    # Borrow the disjoint fields separately. Capturing the whole adapter
    # would alias the mutable borrow used to advance its source.
    ref callback = function.value()

    # Inlining the driver alone can leave one shared closure in the source
    # loop. Inline this forwarding call so each loop sees its own callbacks.
    @inline(.always)
    def step(var value: T) raises E {ref callback, ref forward} -> Bool:
        return forward(callback, value^)
    done = _drive_source[T, I, E, type_of(step), resume, selecting](source, step)
    return done


@inline(.always)
def _drive_stateful_stage[
    T: Movable & Deinitable, I: Iterator, F: Movable & Deinitable, S: Movable & Deinitable,
    E: AnyType, Forward: def(mut F, mut S, var T) raises E -> Bool, resume: Bool, selecting: Bool = False,
](
    mut function: _OptionalCell[F], mut source: I, mut done: Bool, mut state: S, mut forward: Forward
) raises E -> Bool:
    # Split the state from the other fields before capturing it. A closure
    # over self.carry or self.prefix would also borrow the source and callback.
    def step(mut callback: F, var value: T) raises E {ref state, ref forward} -> Bool:
        return forward(callback, state, value^)
    return _drive_stage[T, I, F, E, type_of(step), resume, selecting](function, source, done, step)


trait _InlineNext:
    """Expose stored callbacks to the loop that pulls through Iter.

    This marker supplies no traversal capabilities. Resumable stages declare
    _Resumable separately so tuning cannot change their execution contract.
    In particular, forcing it on filter_map slows dense manual pulls.
    """
    ...


# Inline optional cells preserve native callback witnesses on Mojo 1.2. Each
# adapter initializes its cell once and borrows it mutably for every pull;
# ordinary native destruction still releases captures exactly once.
@fieldwise_init
struct _Map[T: Movable & Deinitable, U: Movable & Deinitable,
            I: Iterator, F: Movable & Deinitable = def(var T) thin -> U,
            apply: def(mut F, var T) thin -> U = _apply_lazy_unary[T, U, F]](
    Iterator, IterableOwned, _Remaining, _Resumable, _InlineNext
):
    comptime Element = Self.U
    comptime IteratorOwnedType = Self
    var _function: _OptionalCell[Self.F]
    var source: Self.I
    var done: Bool

    def __init__(out self, var function: Self.F, var source: Self.I, done: Bool):
        self._function = Optional(function^)
        self.source = source^
        self.done = done

    def __iter__(var self) -> Self:
        return self^

    def _remaining_count(self) -> Optional[Int]:
        return _remaining_count(self.source, self.done)

    comptime _Output = Self.Element

    @inline(.always)
    def _drive[E: AnyType, Emit: def(var Self._Output) raises E -> Bool, resume: Bool](
        mut self, mut emit: Emit
    ) raises E -> Bool:
        def forward(mut function: Self.F, var value: Self.T) raises E {ref emit} -> Bool:
            return emit(Self.apply(function, value^))
        return _drive_stage[Self.T, Self.I, Self.F, E, type_of(forward), resume](
            self._function, self.source, self.done, forward)

    @inline(.always)
    def __next__(mut self) raises StopIteration -> Self.Element:
        comptime assert Self.I.Element == Self.T, "map: source element type must match T"
        var item = _next_fused(self.source, self.done)
        var value = rebind_var[Self.T](item^)
        return Self.apply(self._function.value(), value^)

def map[T: Movable & Deinitable, U: Movable & Deinitable, I: Movable & Deinitable, //](
    var source: I, function: def(var T) thin -> U
) -> _Map[T, U, _Source[I]] where _Source[I].Element == T:
    """Lazily apply `function` to each element: `function(x0), function(x1), ...`.

    Each element is moved into the function, so move-only elements and results
    work. Nothing is pulled until the first `next`, and each output pulls one
    element.

    Parameters:
        T: The element type.
        U: The result type.
        I: The source's type: a native iterator, or an owned collection
            (`IterableOwned`, such as `List`), which is consumed.

    Args:
        source: The source, consumed.
        function: A plain function, stored.

    Returns:
        A `MapIterator`, a native iterator of the results.
    """
    return _Map[T, U, _Source[I]](function, _source(source^), False)


def map[T: Movable & Deinitable, U: Movable & Deinitable, I: Movable & Deinitable, //,
        F: _LazyUnary[T, U]](var source: I, var function: F) -> _Map[T, U, _Source[I], F] where _Source[I].Element == T:
    """Lazily apply a closure; move one that owns non-trivial state in with `function^`."""
    return _Map[T, U, _Source[I], F](function^, _source(source^), False)


@fieldwise_init
struct _Filter[T: Movable & Deinitable, I: Iterator,
               F: Movable & Deinitable = def(T) thin -> Bool, inverted: Bool = False](_Resumable, _InlineNext, Iterator, IterableOwned, _Remaining):
    comptime Element = Self.T
    comptime IteratorOwnedType = Self
    var _function: _OptionalCell[Self.F]
    var source: Self.I
    var done: Bool

    def __init__(out self, var function: Self.F, var source: Self.I, done: Bool):
        self._function = Optional(function^)
        self.source = source^
        self.done = done

    def __iter__(var self) -> Self:
        return self^

    def _remaining_count(self) -> Optional[Int]:
        return _selected_count(self.source, self.done)

    comptime _Output = Self.Element

    @inline(.always)
    def _drive[E: AnyType, Emit: def(var Self._Output) raises E -> Bool, resume: Bool](
        mut self, mut emit: Emit
    ) raises E -> Bool:
        def forward(mut function: Self.F, var value: Self.T) raises E {ref emit} -> Bool:
            var accepted = _apply_lazy_predicate[Self.T, Self.F](function, value)
            guard _filter_decision[Self.inverted](accepted) else:
                return True
            return emit(value^)
        return _drive_stage[Self.T, Self.I, Self.F, E, type_of(forward), resume, selecting=True](
            self._function, self.source, self.done, forward)

    @inline(.always)
    def __next__(mut self) raises StopIteration -> Self.Element:
        comptime assert Self.I.Element == Self.T, "filter: source element type must match T"
        return _resume_next[Self.Element](self)

def filter[T: Movable & Deinitable, I: Movable & Deinitable, //](
    var source: I, function: def(T) thin -> Bool
) -> _Filter[T, _Source[I]] where _Source[I].Element == T:
    """Lazily keep the elements `predicate` accepts.

    The predicate borrows each candidate, and the original element is yielded
    unchanged. Each output pulls until a candidate is accepted.

    Parameters:
        T: The element type.
        I: The source's type: a native iterator, or an owned collection
            (`IterableOwned`, such as `List`), which is consumed.

    Args:
        source: The source, consumed.
        function: The predicate, a plain function, stored.

    Returns:
        A `FilterIterator`, a native iterator of the accepted elements.
    """
    return _Filter[T, _Source[I]](function, _source(source^), False)


def filter[T: Movable & Deinitable, I: Movable & Deinitable, //, F: _LazyPredicate[T]](
    var source: I, var function: F
) -> _Filter[T, _Source[I], F] where _Source[I].Element == T:
    """Lazily keep the elements a closure predicate accepts."""
    return _Filter[T, _Source[I], F](function^, _source(source^), False)


def filter_not[T: Movable & Deinitable, I: Movable & Deinitable, //](
    var source: I, function: def(T) thin -> Bool
) -> _Filter[T, _Source[I], def(T) thin -> Bool, True] where _Source[I].Element == T:
    """Lazily retain elements the borrowing predicate rejects.

    Construction pulls nothing. Each next call tests candidates once in source
    order until the predicate returns False. Retained values move unchanged;
    discarded values are destroyed. Exhaustion is fused, and abandoning the
    iterator destroys owned source and callback state without further calls.
    Callbacks cannot raise. Borrowed captures and source origins must remain
    alive and unmoved while used; move an owned closure in with callback^.

    Parameters:
        T: The element type, including origins.
        I: A native iterator or owned iterable, consumed without restarting it.

    Args:
        source: The source, consumed.
        function: The borrowing Bool predicate, stored.

    Returns:
        A FilterNotIterator of the original rejected elements, in source order.
    """
    return _Filter[T, _Source[I], def(T) thin -> Bool, True](function, _source(source^), False)


def filter_not[T: Movable & Deinitable, I: Movable & Deinitable, //, F: _LazyPredicate[T]](
    var source: I, var function: F
) -> _Filter[T, _Source[I], F, True] where _Source[I].Element == T:
    """Lazily retain rejected elements with a stored native closure."""
    return _Filter[T, _Source[I], F, True](function^, _source(source^), False)


def filter_not[I: Movable & Deinitable, C: _BorrowViewable, o: ImmOrigin](var source: I, ref[o] predicate: C
) -> _Filter[_Source[I].Element, _Source[I], C._BorrowView[o], True] where conforms_to(_Source[I].Element, Movable & Deinitable) and C._BorrowView[o].Payload == _Source[I].Element and C._BorrowView[o].Result == Bool and C._BorrowView[o].Failure == Never:
    """Retain a shared predicate until lazy filtering completes or is discarded."""
    return filter_not(source^, predicate._borrow_view())


def filter_not[I: Movable & Deinitable, C: BorrowCallContract & Movable & Deinitable](var source: I, var predicate: C
) -> _Filter[_Source[I].Element, _Source[I], C, True] where conforms_to(_Source[I].Element, Movable & Deinitable) and C.Payload == _Source[I].Element and C.Result == Bool and C.Failure == Never and RepeatableBorrow[C]:
    """Lazily retain rejected elements with an owned library borrowing predicate."""
    return _Filter[_Source[I].Element, _Source[I], C, True](predicate^, _source(source^), False)


@fieldwise_init
struct _FilterMap[T: Movable & Deinitable, U: Movable & Deinitable,
                  I: Iterator, F: Movable & Deinitable = def(var T) thin -> Optional[U]](_Resumable, Iterator, IterableOwned, _Remaining):
    comptime Element = Self.U
    comptime IteratorOwnedType = Self
    var _function: _OptionalCell[Self.F]
    var source: Self.I
    var done: Bool

    def __init__(out self, var function: Self.F, var source: Self.I, done: Bool):
        self._function = Optional(function^)
        self.source = source^
        self.done = done

    def __iter__(var self) -> Self:
        return self^

    def _remaining_count(self) -> Optional[Int]:
        return _selected_count(self.source, self.done)

    comptime _Output = Self.Element

    @inline(.always)
    def _drive[E: AnyType, Emit: def(var Self._Output) raises E -> Bool, resume: Bool](
        mut self, mut emit: Emit
    ) raises E -> Bool:
        def forward(mut function: Self.F, var value: Self.T) raises E {ref emit} -> Bool:
            guard case .some(var item) = _apply_lazy_unary[Self.T, Optional[Self.U], Self.F](
                function, value^
            ) else:
                return True
            return emit(item^)
        return _drive_stage[Self.T, Self.I, Self.F, E, type_of(forward), resume, selecting=True](
            self._function, self.source, self.done, forward)

    @inline(.always)
    def __next__(mut self) raises StopIteration -> Self.Element:
        comptime assert Self.I.Element == Self.T, "filter_map: source element type must match T"
        return _resume_next[Self.Element](self)

def filter_map[T: Movable & Deinitable, U: Movable & Deinitable, I: Movable & Deinitable, R: Movable & Deinitable, //](
    var source: I, function: def(var T) thin -> R
) -> _FilterMap[T, U, _Source[I], def(var T) thin -> R] where _Source[I].Element == T and R == Optional[U]:
    """Lazily apply `function` and keep the present results.

    Each element is moved into the function. Only `None` is skipped: a present
    `Result.Err` is an ordinary output.

    Parameters:
        T: The element type.
        U: The type of a present result.
        I: The source's type: a native iterator, or an owned collection
            (`IterableOwned`, such as `List`), which is consumed.
        R: The callback result, checked against the required output type.

    Args:
        source: The source, consumed.
        function: A plain function returning `Optional[U]`, stored.

    Returns:
        A `FilterMapIterator`, a native iterator of the present results.
    """
    return _FilterMap[T, U, _Source[I], def(var T) thin -> R](function, _source(source^), False)


def filter_map[T: Movable & Deinitable, U: Movable & Deinitable, I: Movable & Deinitable, R: Movable & Deinitable, //,
               F: def(var T) -> R](var source: I, var function: F) -> _FilterMap[T, U, _Source[I], F] where _Source[I].Element == T and R == Optional[U]:
    """Lazily apply a closure returning `Optional[U]` and keep the present results."""
    return _FilterMap[T, U, _Source[I], F](function^, _source(source^), False)


# An inner iterator may borrow an external owner; its native type retains that
# origin. An owned inner collection is consumed into its own native iterator.
# Never construct a self-borrow between two fields of a movable flatten adapter.
@fieldwise_init
struct _Flatten[I: Iterator, S: Movable & Deinitable](
    Iterator, IterableOwned, _Remaining, _Push where conforms_to(_Source[S].Element, Movable & Deinitable)
):
    comptime Inner = _Source[Self.S]
    comptime Element = Self.Inner.Element
    comptime IteratorOwnedType = Self
    var source: Self.I
    var current: Optional[Self.Inner]
    var done: Bool

    def __iter__(var self) -> Self:
        return self^

    def _remaining_count(self) -> Optional[Int]:
        # The last inner cursor can still have items after the final outer pull.
        if self.done:
            return Optional(0)
        if _remaining_count(self.source) != Optional(0):
            return None
        return _remaining_count(self.current.value()) if self.current else Optional(0)

    comptime _Output = downcast[Self.Element, Movable & Deinitable]

    @inline(.always)
    def _drive[E: AnyType, Emit: def(var Self._Output) raises E -> Bool, resume: Bool](
        mut self, mut emit: Emit
    ) raises E -> Bool:
        comptime assert not resume, "only __next__ retains a new inner cursor"
        if self.done:
            return True
        # A caller may already have taken a prefix by hand. Complete that
        # inner iterator before asking the outer source for another.
        if self.current:
            if not _drive_source[Self._Output, Self.Inner, E, Emit](self.current.value(), emit):
                return False
            self.current = None
        def drain(var value: Self.S) raises E {ref emit} -> Bool:
            var inner = _source(value^)
            return _drive_source[Self._Output, Self.Inner, E, Emit](inner, emit)
        return _drive_source[Self.S, Self.I, E, type_of(drain)](self.source, drain)

    def __next__(mut self) raises StopIteration -> Self.Element:
        if self.done: raise StopIteration()
        while True:
            if self.current:
                try:
                    return self.current.value().__next__()
                except:
                    self.current = None
            var item = _next_fused(self.source, self.done)
            self.current = _source(rebind_var[Self.S](item^))


def flatten[I: Movable & Deinitable, S: Movable & Deinitable](
    var source: I
) -> _Flatten[_Source[I], S] where _Source[I].Element == S:
    """Lazily concatenate the inner sources a source yields.

    Each inner source, a native iterator or an owned iterable, is exhausted
    before the next outer element is pulled, and empty inner sources are
    skipped. An inner iterator may borrow an external owner, which must stay
    alive.

    Parameters:
        I: The source's type: a native iterator, or an owned collection
            (`IterableOwned`, such as `List`), which is consumed.
        S: The inner source's type.

    Args:
        source: The source of inner sources, consumed.

    Returns:
        A native iterator of the inner elements, in order.
    """
    return _Flatten[_Source[I], S](_source(source^), None, False)


def flat_map[T: Movable & Deinitable, S: Movable & Deinitable, I: Movable & Deinitable](
    var source: I, function: def(var T) thin -> S
) -> _Flatten[_Map[T, S, _Source[I]], S] where _Source[I].Element == T:
    """Lazily apply `function` and concatenate the inner sources it returns: `flatten(map(source, function))`.

    The returned inner iterator or iterable is kept until it is exhausted or
    the adapter is abandoned.

    Parameters:
        T: The element type.
        S: The returned inner source's type: a native iterator or an owned iterable.
        I: The source's type: a native iterator, or an owned collection
            (`IterableOwned`, such as `List`), which is consumed.

    Args:
        source: The source, consumed.
        function: A plain function, stored.

    Returns:
        A `FlatMapIterator`, a native iterator of the inner elements.
    """
    var mapped = map(source^, function)
    return flatten(mapped^)


# Keep T/U aligned with the native alias: the tested T/S spelling loses
# callable conformance through the nested map on Mojo 1.1.0.
def flat_map[T: Movable & Deinitable, U: Movable & Deinitable, I: Movable & Deinitable, //,
             F: _LazyUnary[T, U]](var source: I, var function: F) -> _Flatten[_Map[T, U, _Source[I], F], U] where _Source[I].Element == T:
    """Lazily apply a closure and concatenate the inner sources it returns."""
    comptime assert conforms_to(U, Iterator) or conforms_to(U, IterableOwned), "flat_map: native inner required"
    var mapped = map(source^, function^)
    return flatten(mapped^)


struct _ScanDriver[A: Movable & Deinitable, T: Movable & Deinitable, Y: Movable & Deinitable,
                   I: Iterator, F: Movable & Deinitable, initial_snapshot: Bool,
                   apply: def(mut F, var A, var T) thin -> Tuple[A,Y]](Iterator, IterableOwned, _Remaining, _Resumable, _InlineNext):
    comptime Element = Self.Y
    comptime _Output = Self.Element
    comptime IteratorOwnedType = Self
    var _function: _OptionalCell[Self.F]
    var carry: _Carry[Self.A]
    var source: Self.I
    var started: Bool
    var done: Bool

    def __init__(out self, var function: Self.F, var initial: Self.A, var source: Self.I,
                 started: Bool, done: Bool):
        self._function = Optional(function^)
        self.carry = _Carry(initial^)
        self.source = source^
        self.started = started
        self.done = done

    def _remaining_count(self) -> Optional[Int]:
        var count = _remaining_count(self.source, self.done)
        comptime if Self.initial_snapshot:
            if not self.started and not self.done:
                if not count or count.value() == Int.max:
                    return None
                return Optional(count.value() + 1)
        return count

    def __iter__(var self) -> Self:
        return self^

    @inline(.always)
    def _drive[E: AnyType, Emit: def(var Self._Output) raises E -> Bool, resume: Bool](
        mut self, mut emit: Emit
    ) raises E -> Bool:
        comptime if Self.initial_snapshot:
            comptime assert conforms_to(Self.A, Copyable) and Self.Y == Self.A
            if not self.started and not self.done:
                self.started = True
                if not emit(rebind_var[Self.Y](self.carry.snapshot())):
                    return False
        def forward(
            mut function: Self.F, mut carry: _Carry[Self.A], var value: Self.T
        ) raises E {ref emit} -> Bool:
            # Restore the carry before the consumer can stop or raise.
            var pair = Self.apply(function, carry.take(), value^)
            return emit(carry.replace(pair^))
        return _drive_stateful_stage[
            Self.T, Self.I, Self.F, _Carry[Self.A], E, type_of(forward), resume
        ](self._function, self.source, self.done, self.carry, forward)

    @inline(.always)
    def __next__(mut self) raises StopIteration -> Self.Element:
        comptime assert Self.I.Element == Self.T, "scan_left: source element type must match T" if Self.initial_snapshot else "scan_map: source element type must match T"
        return _resume_next[Self.Element](self)


comptime _Scan[A: Copyable & Deinitable, T: Movable & Deinitable, I: Iterator,
               F: Movable & Deinitable = def(var A, var T) thin -> A] = _ScanDriver[A,T,A,I,F,True,_snapshot_step[A,T,F]]


def scan_left[A: Copyable & Deinitable, T: Movable & Deinitable, I: Movable & Deinitable, R: Movable & Deinitable](
    var source: I, var initial: A, function: def(var A, var T) thin -> R
) -> _Scan[A, T, _Source[I], def(var A, var T) thin -> R] where _Source[I].Element == T and R == A:
    """Lazily yield `initial` and then the accumulator after each step: `n + 1` values for `n` elements.

    The initial value is yielded before the first pull. Each yielded value is a
    native copy of the accumulator, so retaining them costs their storage; a
    shared-reference payload is not deep-cloned. For an eager scan with separate
    carry and output values and no copies, use `fp.control.scan`.

    Parameters:
        A: The accumulator type, which must be `Copyable`.
        T: The element type.
        I: The source's type: a native iterator, or an owned collection
            (`IterableOwned`, such as `List`), which is consumed.
        R: The callback result, checked against the required output type.

    Args:
        source: The source, consumed.
        initial: The first accumulator, consumed.
        function: A plain function `(var A, var T) -> A`, stored.

    Returns:
        A `ScanIterator`, a native iterator of the accumulator snapshots.
    """
    return _Scan[A, T, _Source[I], def(var A, var T) thin -> R](function, initial^, _source(source^), False, False)


def scan_left[A0: Copyable & Deinitable, A: Copyable & Deinitable, T: Movable & Deinitable, I: Movable & Deinitable, R: Movable & Deinitable, //,
              F: def(var A, var T) -> R](var source: I, var initial: A0, var function: F) -> _Scan[A, T, _Source[I], F] where A0 == A and _Source[I].Element == T and R == A:
    """Lazily yield the snapshots of a scan with a closure step."""
    # initial has its own type parameter: a closure input fixed by an earlier
    # argument crashes Mojo 1.2 on mismatched callbacks; where relates them.
    return _Scan[A, T, _Source[I], F](function^, rebind_var[A](initial^), _source(source^), False, False)


def collect_list[T: Movable & Deinitable, I: Movable & Deinitable](
    var source: I
) -> List[T] where _Source[I].Element == T:
    """Collect every element of a source into a `List`, in order.

    Parameters:
        T: The element type.
        I: The source's type: a native iterator, or an owned collection
            (`IterableOwned`, such as `List`), which is consumed.

    Args:
        source: The source, consumed.

    Returns:
        A `List` of the elements, moved in; empty for an empty source.
    """
    return _collect_list[T, I](source^)


def find[P: Movable & Deinitable, I: Movable & Deinitable, //, F: def(P) -> Bool, T: Movable & Deinitable = P](
    var source: I, predicate: F
) -> Optional[T] where _Source[I].Element == T and P == T:
    """Return the first element `predicate` accepts, without pulling another.

    The predicate borrows each candidate; the accepted element is returned as
    it is, and rejected ones are destroyed.

    Parameters:
        P: The callback input, inferred with its origins.
        I: The source's type: a native iterator, or an owned collection
            (`IterableOwned`, such as `List`), which is consumed.
        F: The predicate's type: a plain function or a closure.
        T: The requested element type; defaults to P and must match it.

    Args:
        source: The source, consumed.
        predicate: The predicate, borrowed.

    Returns:
        The first accepted element, or `None` when there is none.
    """
    return rebind_var[Optional[T]](_find[P, I, Never, F, _predicate_plain[P, Bool, F]](predicate, source^))

def any[P: Movable & Deinitable, I: Movable & Deinitable, //, F: def(P) -> Bool, T: Movable & Deinitable = P](
    var source: I, predicate: F
) -> Bool where _Source[I].Element == T and P == T:
    """Whether `predicate` accepts some element; stops at the first accepted one.

    Parameters:
        P: The callback input, inferred with its origins.
        I: The source's type: a native iterator, or an owned collection
            (`IterableOwned`, such as `List`), which is consumed.
        F: The predicate's type: a plain function or a closure.
        T: The requested element type; defaults to P and must match it.

    Args:
        source: The source, consumed.
        predicate: The predicate, borrowed; it borrows each candidate.

    Returns:
        `True` at the first accepted element; `False` for an empty source.
    """
    return _quantify[False, P, I, Never, F, _predicate_plain[P, Bool, F]](predicate, source^)


def all[P: Movable & Deinitable, I: Movable & Deinitable, //, F: def(P) -> Bool, T: Movable & Deinitable = P](
    var source: I, predicate: F
) -> Bool where _Source[I].Element == T and P == T:
    """Whether `predicate` accepts every element; stops at the first rejected one.

    Parameters:
        P: The callback input, inferred with its origins.
        I: The source's type: a native iterator, or an owned collection
            (`IterableOwned`, such as `List`), which is consumed.
        F: The predicate's type: a plain function or a closure.
        T: The requested element type; defaults to P and must match it.

    Args:
        source: The source, consumed.
        predicate: The predicate, borrowed; it borrows each candidate.

    Returns:
        `False` at the first rejected element; `True` for an empty source.
    """
    return _quantify[True, P, I, Never, F, _predicate_plain[P, Bool, F]](predicate, source^)


def find[P: Movable & Deinitable, I: Movable & Deinitable, E: Movable & Deinitable, //,
         F: def(P) raises E -> Bool, T: Movable & Deinitable = P](
    var source: I, predicate: F
) raises E -> Optional[T] where _Source[I].Element == T and P == T:
    """Return the first accepted element with a raising predicate; its error stops the search."""
    return rebind_var[Optional[T]](_find[P, I, E, F, _predicate_raising[P, E, Bool, F]](predicate, source^))

def any[P: Movable & Deinitable, I: Movable & Deinitable, E: Movable & Deinitable, //,
         F: def(P) raises E -> Bool, T: Movable & Deinitable = P](
    var source: I, predicate: F
) raises E -> Bool where _Source[I].Element == T and P == T:
    """Whether a raising predicate accepts some element; its error stops the search."""
    return _quantify[False, P, I, E, F, _predicate_raising[P, E, Bool, F]](predicate, source^)


def all[P: Movable & Deinitable, I: Movable & Deinitable, E: Movable & Deinitable, //,
         F: def(P) raises E -> Bool, T: Movable & Deinitable = P](
    var source: I, predicate: F
) raises E -> Bool where _Source[I].Element == T and P == T:
    """Whether a raising predicate accepts every element; its error stops the search."""
    return _quantify[True, P, I, E, F, _predicate_raising[P, E, Bool, F]](predicate, source^)


def find[P: Movable & Deinitable, I: Movable & Deinitable, E: Movable & Deinitable, //, T: Movable & Deinitable = P](
    var source: I, predicate: def(P) raises E thin -> Bool
) raises E -> Optional[T] where _Source[I].Element == T and P == T:
    """Preserve a plain raising predicate's thin representation, including Never."""
    return rebind_var[Optional[T]](_find[P, I, E, def(P) raises E thin -> Bool, _predicate_thin[P, E]](predicate, source^))


def any[P: Movable & Deinitable, I: Movable & Deinitable, E: Movable & Deinitable, //, T: Movable & Deinitable = P](
    var source: I, predicate: def(P) raises E thin -> Bool
) raises E -> Bool where _Source[I].Element == T and P == T:
    """Preserve a plain raising predicate's thin representation, including Never."""
    return _quantify[False, P, I, E, def(P) raises E thin -> Bool, _predicate_thin[P, E]](predicate, source^)


def all[P: Movable & Deinitable, I: Movable & Deinitable, E: Movable & Deinitable, //, T: Movable & Deinitable = P](
    var source: I, predicate: def(P) raises E thin -> Bool
) raises E -> Bool where _Source[I].Element == T and P == T:
    """Preserve a plain raising predicate's thin representation, including Never."""
    return _quantify[True, P, I, E, def(P) raises E thin -> Bool, _predicate_thin[P, E]](predicate, source^)


# Stable return-annotation names for values constructed by the lazy factories.
# Retain the concrete callback and source (including their native origins).
# Factories constrain source elements; advancement checks nominal equality too.
# Keeping these aliases unconstrained permits nested generic return annotations.
comptime MapIterator[T: Movable & Deinitable, U: Movable & Deinitable, I: Iterator, F: Movable & Deinitable = def(var T) thin -> U] = _Map[T, U, I, F]
"""The type `map` returns, for a generic function's return annotation.

Parameters:
    T: The element type.
    U: The result type.
    I: The native iterator over the source.
    F: The function's type; the thin function type by default.
"""

comptime ScanIterator[A: Copyable & Deinitable, T: Movable & Deinitable, I: Iterator, F: Movable & Deinitable = def(var A, var T) thin -> A] = _Scan[A, T, I, F]
"""The type `scan_left` returns, for a generic function's return annotation.

Parameters:
    A: The accumulator type.
    T: The element type.
    I: The native iterator over the source.
    F: The step's type; the thin function type by default.
"""


comptime FilterNotIterator[T: Movable & Deinitable, I: Iterator, F: Movable & Deinitable = def(T) thin -> Bool] = _Filter[T, I, F, True]
"""The type filter_not returns, for a generic function's return annotation.

Parameters:
    T: The element type.
    I: The native iterator over the source.
    F: The predicate's type; the thin function type by default.
"""


comptime FilterIterator[T: Movable & Deinitable, I: Iterator, F: Movable & Deinitable = def(T) thin -> Bool] = _Filter[T, I, F]
"""The type `filter` returns, for a generic function's return annotation.

Parameters:
    T: The element type.
    I: The native iterator over the source.
    F: The predicate's type; the thin function type by default.
"""
comptime FilterMapIterator[T: Movable & Deinitable, U: Movable & Deinitable, I: Iterator, F: Movable & Deinitable = def(var T) thin -> Optional[U]] = _FilterMap[T, U, I, F]
"""The type `filter_map` returns, for a generic function's return annotation.

Parameters:
    T: The element type.
    U: The type of a present result.
    I: The native iterator over the source.
    F: The function's type; the thin function type by default.
"""
comptime FlatMapIterator[T: Movable & Deinitable, U: Movable & Deinitable, I: Iterator, F: Movable & Deinitable = def(var T) thin -> U] = _Flatten[_Map[T, U, I, F], U]
"""The type `flat_map` returns, for a generic function's return annotation.

Parameters:
    T: The element type.
    U: The inner source the function returns, not the final element.
    I: The native iterator over the source.
    F: The function's type; the thin function type by default.
"""


# Fixed-arity library callbacks use their shared or mutable receiver on each pull.
def map[I: Movable & Deinitable, F: _UnaryViewable, o: ImmOrigin](var source: I, ref[o] function: F
) -> _Map[F._View[o].Arg, F._View[o].Out, _Source[I], F._View[o]] where _Source[I].Element == F._View[o].Arg and F._View[o].Error == Never:
    """Retain a shared callable view in the lazy iterator."""
    return map(source^, function._unary_view())


def map[I: Movable & Deinitable, F: UnaryContract & Movable & Deinitable](var source: I, var function: F
) -> _Map[F.Arg, F.Out, _Source[I], F] where _Source[I].Element == F.Arg and F.Error == Never and RepeatableUnary[F]:
    """Lazily apply a repeatable library unary value, such as a partial or a composition."""
    return _Map[F.Arg, F.Out, _Source[I], F](function^, _source(source^), False)


def filter_map[U: Movable & Deinitable, I: Movable & Deinitable, F: UnaryContract & Movable & Deinitable](var source: I, var function: F
) -> _FilterMap[F.Arg, U, _Source[I], F] where _Source[I].Element == F.Arg and F.Out == Optional[U] and F.Error == Never and RepeatableUnary[F]:
    """Lazily apply a repeatable library unary callback with an explicit Optional payload binding."""
    return _FilterMap[F.Arg, U, _Source[I], F](function^, _source(source^), False)


def filter_map[I: Movable & Deinitable, F: UnaryContract & Movable & Deinitable, //](var source: I, var function: F
) -> _FilterMap[F.Arg, _OptionalElement[F.Out], _Source[I], F] where _Source[I].Element == F.Arg and F.Out == Optional[_OptionalElement[F.Out]] and F.Error == Never and RepeatableUnary[F]:
    """Infer the Optional payload and move a library callable into the iterator."""
    return filter_map[U=_OptionalElement[F.Out]](source^, function^)


def filter_map[I: Movable & Deinitable, F: _UnaryViewable, o: ImmOrigin, //,
               U: Movable & Deinitable = _OptionalElement[F._View[o].Out]](
    var source: I, ref[o] function: F
) -> _FilterMap[F._View[o].Arg, U, _Source[I], F._View[o]] where _Source[I].Element == F._View[o].Arg and F._View[o].Out == Optional[U] and F._View[o].Error == Never:
    """Infer the Optional payload and retain a shared callback until consumption."""
    return filter_map[U=U](source^, function._unary_view())


def flat_map[I: Movable & Deinitable, F: _UnaryViewable, o: ImmOrigin](var source: I, ref[o] function: F
) -> _Flatten[_Map[F._View[o].Arg, F._View[o].Out, _Source[I], F._View[o]], F._View[o].Out] where _Source[I].Element == F._View[o].Arg and F._View[o].Error == Never:
    """Retain a shared callable view in the lazy iterator."""
    return flat_map(source^, function._unary_view())


def flat_map[I: Movable & Deinitable, F: UnaryContract & Movable & Deinitable](var source: I, var function: F
) -> _Flatten[_Map[F.Arg, F.Out, _Source[I], F], F.Out] where _Source[I].Element == F.Arg and F.Error == Never and RepeatableUnary[F]:
    """Lazily apply a repeatable library unary value and concatenate the inner sources it returns."""
    return flatten(map(source^, function^))


def scan_left[A: Copyable & Deinitable, I: Movable & Deinitable, F: BinaryContract & Movable & Deinitable](var source: I, var initial: A, var function: F
) -> _Scan[A, F.Second, _Source[I], F] where F.First == A and F.Second == _Source[I].Element and F.Out == A and F.Error == Never and RepeatableBinary[F]:
    """Lazily yield the snapshots of a scan with a shared or mutable library binary step."""
    return _Scan[A, F.Second, _Source[I], F](function^, initial^, _source(source^), False, False)


def scan_left[A: Copyable & Deinitable, I: Movable & Deinitable, F: _BinaryViewable, o: ImmOrigin](
    var source: I, var initial: A, ref[o] function: F
) -> _Scan[A, F.Second, _Source[I], _SharedBinaryRef[F, o]] where F.First == A and F.Second == _Source[I].Element and F.Out == A and F.Error == Never:
    """Retain a shared step while yielding the same native accumulator snapshots."""
    return scan_left(source^, initial^, _SharedBinaryRef[F, o](Pointer(to=function)))


def filter[I: Movable & Deinitable, C: _BorrowViewable, o: ImmOrigin](var source: I, ref[o] predicate: C
) -> _Filter[_Source[I].Element, _Source[I], C._BorrowView[o]] where conforms_to(_Source[I].Element, Movable & Deinitable) and C._BorrowView[o].Payload == _Source[I].Element and C._BorrowView[o].Result == Bool and C._BorrowView[o].Failure == Never:
    """Retain a shared predicate until lazy filtering completes or is discarded."""
    return filter(source^, predicate._borrow_view())


def filter[I: Movable & Deinitable, C: BorrowCallContract & Movable & Deinitable](var source: I, var predicate: C
) -> _Filter[_Source[I].Element, _Source[I], C] where conforms_to(_Source[I].Element, Movable & Deinitable) and C.Payload == _Source[I].Element and C.Result == Bool and C.Failure == Never and RepeatableBorrow[C]:
    """Lazily keep the elements a `BorrowCallable` predicate accepts."""
    return _Filter[_Source[I].Element, _Source[I], C](predicate^, _source(source^), False)


def find[I: Movable & Deinitable, C: BorrowCallable](var source: I, predicate: C
) raises C.Failure -> Optional[_Source[I].Element] where conforms_to(_Source[I].Element, Movable & Deinitable) and C.Payload == _Source[I].Element and C.Result == Bool:
    """Return the first element a `BorrowCallable` predicate accepts."""
    return _find[_Source[I].Element, I, C.Failure, C, _predicate_callable[_Source[I].Element, C]](predicate, source^)


def any[I: Movable & Deinitable, C: BorrowCallable](var source: I, predicate: C
) raises C.Failure -> Bool where conforms_to(_Source[I].Element, Movable & Deinitable) and C.Payload == _Source[I].Element and C.Result == Bool:
    """Whether a `BorrowCallable` predicate accepts some element."""
    return _quantify[False, _Source[I].Element, I, C.Failure, C, _predicate_callable[_Source[I].Element, C]](predicate, source^)


def all[I: Movable & Deinitable, C: BorrowCallable](var source: I, predicate: C
) raises C.Failure -> Bool where conforms_to(_Source[I].Element, Movable & Deinitable) and C.Payload == _Source[I].Element and C.Result == Bool:
    """Whether a `BorrowCallable` predicate accepts every element."""
    return _quantify[True, _Source[I].Element, I, C.Failure, C, _predicate_callable[_Source[I].Element, C]](predicate, source^)


@fieldwise_init
struct _Test[C: BorrowCallContract & Movable & Deinitable, all_values: Bool](Fold):
    var predicate: Self.C
    comptime Input = downcast[Self.C.Payload, Movable & Deinitable]
    comptime Acc = Bool
    comptime Error = Self.C.Failure
    comptime Policy = _BoolLive[Self.all_values]

    def start(mut self) -> Bool:
        return Self.Policy.start()

    @staticmethod
    def live(ref acc: Bool) -> Bool:
        return Self.Policy.live(acc)

    def step(mut self, var acc: Bool, ref item: Self.Input) raises Self.Error -> Bool:
        comptime assert Self.Input == Self.C.Payload and Self.C.Result == Bool and RepeatableBorrow[Self.C]
        return _predicate_repeated[Self.Input, Self.C, origin_of(self.predicate)](item, Pointer(to=self.predicate))


# --- iterator expansion syntax (generated) ---
# Generated by scripts/generate_plain_overloads.py; algorithms live in the operation owners.

def find[I: Movable & Deinitable, C: BorrowCallContract & Movable & Deinitable](var source: I, var predicate: C) raises C.Failure -> Optional[_Source[I].Element] where conforms_to(_Source[I].Element, Movable & Deinitable) and C.Payload == _Source[I].Element and C.Result == Bool and RepeatableBorrow[C]:
    """Search with an owned repeatable borrowing predicate, preferring its mutable receiver.
    """
    return _find[_Source[I].Element, I, C.Failure, Pointer[C, origin_of(predicate)], _predicate_repeated[_Source[I].Element, C, origin_of(predicate)]](Pointer(to=predicate), source^)

def any[I: Movable & Deinitable, C: BorrowCallContract & Movable & Deinitable](var source: I, var predicate: C) raises C.Failure -> Bool where conforms_to(_Source[I].Element, Movable & Deinitable) and C.Payload == _Source[I].Element and C.Result == Bool and RepeatableBorrow[C]:
    """Search with an owned repeatable borrowing predicate, preferring its mutable receiver.
    """
    return _quantify[False, _Source[I].Element, I, C.Failure, Pointer[C, origin_of(predicate)], _predicate_repeated[_Source[I].Element, C, origin_of(predicate)]](Pointer(to=predicate), source^)

def all[I: Movable & Deinitable, C: BorrowCallContract & Movable & Deinitable](var source: I, var predicate: C) raises C.Failure -> Bool where conforms_to(_Source[I].Element, Movable & Deinitable) and C.Payload == _Source[I].Element and C.Result == Bool and RepeatableBorrow[C]:
    """Search with an owned repeatable borrowing predicate, preferring its mutable receiver.
    """
    return _quantify[True, _Source[I].Element, I, C.Failure, Pointer[C, origin_of(predicate)], _predicate_repeated[_Source[I].Element, C, origin_of(predicate)]](Pointer(to=predicate), source^)

def any[T: Movable & Deinitable, R: Movable & Deinitable, //, F: def(T) -> R](
    var predicate: F,
) -> _Test[_NativeBorrowMut[T, R, F], False] where R == Bool:
    """Build a consumer that stops at the first True predicate result.

    Parameters:
        T: The borrowed input type.
        R: The predicate result, required to be Bool.
        F: The native predicate with its captures.

    Args:
        predicate: The predicate, consumed without invocation.

    Returns:
        A short-circuiting fold returning False on empty input.
    """
    return _Test[_NativeBorrowMut[T, R, F], False](_NativeBorrowMut[T, R, F](predicate^))


def any[T: Movable & Deinitable, R: Movable & Deinitable, //, E: Movable & Deinitable, F: def(T) raises E -> R](
    var predicate: F,
) -> _Test[_NativeBorrowMut[T, R, F, False, E, True], False] where R == Bool:
    """Build a consumer that stops at the first True predicate result.

    Parameters:
        T: The borrowed input type.
        R: The predicate result, required to be Bool.
        E: The exact predicate error.
        F: The native predicate with its captures.

    Args:
        predicate: The predicate, consumed without invocation.

    Returns:
        A short-circuiting fold returning False on empty input.
    """
    return _Test[_NativeBorrowMut[T, R, F, False, E, True], False](_NativeBorrowMut[T, R, F, False, E, True](predicate^))


def any[C: BorrowCallContract & Movable & Deinitable](
    var predicate: C,
) -> _Test[C, False] where RepeatableBorrow[C] and C.Result == Bool and conforms_to(C.Payload, Movable & Deinitable):
    """Build a short-circuiting fold from a repeatable borrowing predicate.

    Parameters:
        C: The callable type, preserving receiver mode and origins.

    Args:
        predicate: The callback, moved into the consumer.

    Returns:
        A consumer that stops at the first True answer.
    """
    return _Test[C, False](predicate^)


def all[T: Movable & Deinitable, R: Movable & Deinitable, //, F: def(T) -> R](
    var predicate: F,
) -> _Test[_NativeBorrowMut[T, R, F], True] where R == Bool:
    """Build a consumer that stops at the first False predicate result.

    Parameters:
        T: The borrowed input type.
        R: The predicate result, required to be Bool.
        F: The native predicate with its captures.

    Args:
        predicate: The predicate, consumed without invocation.

    Returns:
        A short-circuiting fold returning True on empty input.
    """
    return _Test[_NativeBorrowMut[T, R, F], True](_NativeBorrowMut[T, R, F](predicate^))


def all[T: Movable & Deinitable, R: Movable & Deinitable, //, E: Movable & Deinitable, F: def(T) raises E -> R](
    var predicate: F,
) -> _Test[_NativeBorrowMut[T, R, F, False, E, True], True] where R == Bool:
    """Build a consumer that stops at the first False predicate result.

    Parameters:
        T: The borrowed input type.
        R: The predicate result, required to be Bool.
        E: The exact predicate error.
        F: The native predicate with its captures.

    Args:
        predicate: The predicate, consumed without invocation.

    Returns:
        A short-circuiting fold returning True on empty input.
    """
    return _Test[_NativeBorrowMut[T, R, F, False, E, True], True](_NativeBorrowMut[T, R, F, False, E, True](predicate^))


def all[C: BorrowCallContract & Movable & Deinitable](
    var predicate: C,
) -> _Test[C, True] where RepeatableBorrow[C] and C.Result == Bool and conforms_to(C.Payload, Movable & Deinitable):
    """Build a short-circuiting fold from a repeatable borrowing predicate.

    Parameters:
        C: The callable type, preserving receiver mode and origins.

    Args:
        predicate: The callback, moved into the consumer.

    Returns:
        A consumer that stops at the first False answer.
    """
    return _Test[C, True](predicate^)
# --- end iterator expansion syntax ---
