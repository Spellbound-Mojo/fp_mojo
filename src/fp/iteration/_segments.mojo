"""Overlapping pairs and consecutive runs over an ordered source or a finite view."""

from std.builtin.rebind import rebind_var
from std.iter import Iterator, IterableOwned
from fp.algebra.monoids import IntSumMonoid
from fp.algebra.protocols import Semigroup, _SemigroupBinary
from fp.callables._receiver import _binary_repeated_as
from fp.callables._scan import _Carry
from fp.callables._transforms import _TupleWith
from ._advance import _Remaining, _Source, _remaining_count, _source
from ._views import _IndexedView
from ._terminal import _Resumable, _drive as _drive_source, _resume_next
from .adapters import _Map
from .derived import tuple_right


def _pair_count(n: Int) -> Int:
    return max(0, n - 1)


struct _Neighbors[
    T: Movable & Deinitable, U: Movable & Deinitable, I: Iterator,
    step: def(var T, var T) thin -> Tuple[T, Optional[U]], flush: Bool,
](Iterator, IterableOwned, _Remaining, _Resumable):
    """Each step retains one owner. Only a run emits that owner at exhaustion."""
    comptime Element = Self.U
    comptime _Output = Self.Element
    comptime IteratorOwnedType = Self
    var source: Self.I
    var pending: _Carry[Self.T]
    var done: Bool

    def __init__(out self, var source: Self.I):
        comptime assert Self.I.Element == Self.T
        self.source = source^
        self.pending = _Carry[Self.T]()
        self.done = False

    def __iter__(var self) -> Self:
        return self^

    def _remaining_count(self) -> Optional[Int]:
        var n = _remaining_count(self.source, self.done)
        if not n:
            return None
        comptime if Self.flush:
            # At most one candidate needs no equality test.
            if n.value() == 0:
                return Optional(1 if self.pending.value else 0)
            if n.value() == 1 and not self.pending.value:
                return Optional(1)
            return None
        else:
            return n if self.pending.value else Optional(_pair_count(n.value()))

    @inline(.always)
    def _drive[E: AnyType, Emit: def(var Self._Output) raises E -> Bool, resume: Bool](
        mut self, mut emit: Emit
    ) raises E -> Bool:
        # Split fields before capturing the carry. A closure over self would
        # also borrow the mutable iterator being driven.
        return Self._forward[E, Emit, resume](self.source, self.pending, self.done, emit)

    @staticmethod
    @inline(.always)
    def _forward[E: AnyType, Emit: def(var Self.U) raises E -> Bool, resume: Bool](
        mut source: Self.I, mut held: _Carry[Self.T], mut done: Bool, mut emit: Emit
    ) raises E -> Bool:
        if done:
            return True
        def accept(var item: Self.T) raises E {ref held, ref emit} -> Bool:
            if not held.value:
                held.value = Optional(item^)
                return True
            var earlier = held.take()
            # Restore the new neighbor before the consumer can stop or raise.
            var output = held.replace(Self.step(earlier^, item^))
            if output:
                return emit(output.unsafe_take())
            return True
        if not _drive_source[Self.T, Self.I, E, type_of(accept), resume](source, accept):
            return False
        done = True
        if held.value:
            var last = held.take()
            comptime if Self.flush:
                comptime assert Self.U == Self.T
                return emit(rebind_var[Self.U](last^))
            else:
                _ = last^
        return True

    @inline(.always)
    def __next__(mut self) raises StopIteration -> Self.Element:
        return _resume_next[Self.Element](self)


def _overlap[T: Movable & Deinitable, U: Movable & Deinitable,
             project: def(T, T) thin -> U](
    var earlier: T, var later: T
) -> Tuple[T, Optional[U]]:
    # The projection borrows both elements. The later one participates again.
    var output = project(earlier, later)
    return (later^, Optional(output^))


def _adjacent[T: Movable & Deinitable, U: Movable & Deinitable,
              project: def(T, T) thin -> U, V: Movable & Deinitable](
    var source: V
) -> _Neighbors[T, U, _Source[V], _overlap[T, U, project], False] where _Source[V].Element == T:
    return _Neighbors[T, U, _Source[V], _overlap[T, U, project], False](_source(source^))


@fieldwise_init
struct _AdjacentView[V: _IndexedView, U: Movable & Deinitable,
                     project: def(V.Element, V.Element) thin -> U](_IndexedView):
    """Only independent reads may revisit the shared position of neighboring pairs."""
    comptime Element = Self.U
    var source: Self.V

    def __len__(self) -> Int:
        return _pair_count(len(self.source))

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        var left = self.source._read(index)
        return Self.project(left, self.source._read(index + 1))


comptime _Entry[K: Movable & Deinitable, S: Semigroup] = Tuple[K, S.Value]


@inline(.always)
def _same_run[K: Equatable & Movable & Deinitable, S: Semigroup](
    left: _Entry[K, S], right: _Entry[K, S]
) -> Bool:
    # Keys must form an equivalence relation. The ordered fold keeps the
    # first key, while a parallel head test sees its immediate predecessor.
    return left[0] == right[0]


@inline(.always)
def _merge_run[K: Equatable & Movable & Deinitable, S: Semigroup](
    var earlier: _Entry[K, S], var later: _Entry[K, S]
) -> Tuple[_Entry[K, S], Optional[_Entry[K, S]]]:
    comptime assert S.Error == Never, "lazy runs require a non-raising semigroup"
    if not _same_run[K, S](earlier, later):
        return (later^, Optional(earlier^))
    var (key, first) = earlier^
    var (other, second) = later^
    _ = other^
    # Use the native receiver bridge to expose the verified Never effect.
    var combine = _SemigroupBinary[S]()
    return ((key^, _binary_repeated_as[Never](combine, first^, second^)), None)


comptime _Runs[K: Equatable & Movable & Deinitable, S: Semigroup, I: Iterator] = (
    _Neighbors[_Entry[K, S], _Entry[K, S], I, _merge_run[K, S], True]
)


def _reduce_runs[K: Equatable & Movable & Deinitable, S: Semigroup, V: Movable & Deinitable](
    var source: V
) -> _Runs[K, S, _Source[V]] where _Source[V].Element == _Entry[K, S]:
    return _Runs[K, S, _Source[V]](_source(source^))


def _run_lengths[K: Equatable & Movable & Deinitable, V: Movable & Deinitable](
    var source: V
) -> _Runs[
    K, IntSumMonoid, _Map[K, Tuple[K, Int], _Source[V], _TupleWith[K, Int, False]]
] where _Source[V].Element == K:
    # Require each finite run length to fit Int, as for other native Int sums.
    return _reduce_runs[K, IntSumMonoid](tuple_right[T=K](Int(1), source^))


@fieldwise_init
struct _RunHeads[K: Equatable & Movable & Deinitable, S: Semigroup, V: _IndexedView](_IndexedView):
    """One candidate per position. Only the head owns the reduction of a run."""
    comptime Item = _Entry[Self.K, Self.S]
    comptime Element = Optional[Self.Item]
    var source: Self.V

    def __len__(self) -> Int:
        return len(self.source)

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        comptime assert Self.V.Element == Self.Item
        var current = rebind_var[Self.Item](self.source._read(index))
        if index > 0:
            var previous = rebind_var[Self.Item](self.source._read(index - 1))
            if _same_run[Self.K, Self.S](previous, current):
                return None
        # A device thread has a bounded domain and no shared cursor. Stop at
        # the same transition as the ordered driver, discarding its lookahead.
        for i in range(index + 1, len(self.source)):
            var item = rebind_var[Self.Item](self.source._read(i))
            var (pending, complete) = _merge_run[Self.K, Self.S](current^, item^)
            if complete:
                return complete^
            current = pending^
        return Optional(current^)
