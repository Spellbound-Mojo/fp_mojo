"""Experimental adjacent projections and independent reads over runs."""

from std.builtin.rebind import rebind_var
from fp.algebra.protocols import Semigroup
from fp.iteration._sources import _IndexedView
from fp.iteration._advance import _Source, _source
from fp.iteration.runs import _Entry, _Neighbors, _merge_run, _pair_count, _same_run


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


@inline(.always)
def _starts_run[K: Equatable & Movable & Deinitable, S: Semigroup, V: _IndexedView](
    source: V, index: Int, current: _Entry[K, S],
) -> Bool:
    comptime assert V.Element == _Entry[K, S]
    if index == 0:
        return True
    var previous = rebind_var[_Entry[K, S]](source._read(index - 1))
    return not _same_run[K, S](previous, current)


@fieldwise_init
struct _Flagged[V: _IndexedView, K: Equatable & Movable & Deinitable, S: Semigroup](_IndexedView):
    """Expose the same consecutive-key boundary to an independent prefix."""
    comptime Element = Tuple[Bool, Self.S.Value]
    var source: Self.V

    def __len__(self) -> Int:
        return len(self.source)

    def _read(self, index: Int) -> Self.Element:
        comptime Item = _Entry[Self.K, Self.S]
        comptime assert Self.V.Element == Item
        var current = rebind_var[Item](self.source._read(index))
        var head = _starts_run[Self.K, Self.S](self.source, index, current)
        var (key, value) = current^
        _ = key^
        return (head, value^)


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
        if not _starts_run[Self.K, Self.S](self.source, index, current):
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
