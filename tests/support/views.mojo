"""Experimental indexed sources and transformations for the iterator clients."""
from std.iter import iter
from std.collections import Array
from fp._internal.native_collections import _TrivialArrayElement, _read_array
from fp.iteration._views import _Pointwise, _ZipView, _Stride, _Reindexed, _window_unchecked
from fp.iteration._sources import _IndexedCursor, _IndexedView, _SpanCursor, _SpanView, _in_domain
from fp.iteration._properties import _HasIntFacts, _IntFacts
from fp.iteration._view_facts import _facts, _int_at
from fp.iteration._advance import _remaining_count, _shorter


@fieldwise_init
struct _ArrayView[T: Copyable & Deinitable, N: Int](_IndexedView):
    """Keep the inline owner opt-in until its stack and move costs are bounded."""
    comptime Element = Self.T
    var items: Array[Self.T, Self.N]

    def __len__(self) -> Int:
        return Self.N

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        return _read_array(self.items, index)


def _array_cursor[T: Copyable & Deinitable, N: Int](var items: Array[T, N]) -> (
    _IndexedCursor[_ArrayView[T, N]]
) where _TrivialArrayElement[T]:
    return _ArrayView(items^)._cursor()


@inline(.always)
def _map_one[A: Movable & Deinitable, T: Movable & Deinitable,
             project: def(var A) thin -> T](_operands: type_of(None), var x: A) -> T:
    # Plain thin functions carry no runtime operands.
    return project(x^)


comptime _MapView[V: _IndexedView, T: Movable & Deinitable, project: def(var V.Element) thin -> T] = (
    _Pointwise[V, T, type_of(None), _map_one[V.Element, T, project]]
)


comptime _RangePairs[T: Movable & Deinitable, project: def(var Int, var Int) thin -> T] = (
    _ZipView[_Stride, _Stride, T, project]
)


def _pair_window[T: Movable & Deinitable, project: def(var Int, var Int) thin -> T](
    left: Int, right: Int, length: Int
) -> _RangePairs[T, project]:
    """Bind already checked offsets and length, including at the device boundary."""
    return _RangePairs[T, project](_Stride(left, length, 1), _Stride(right, length, 1))


def _range_pairs[T: Movable & Deinitable, project: def(var Int, var Int) thin -> T](
    left: Int, left_end: Int, right: Int, right_end: Int, *, consumed: Int = 0
) raises -> _RangePairs[T, project]:
    var length = _shorter(
        _remaining_count(iter(range(left, left_end))),
        _remaining_count(iter(range(right, right_end))),
    )
    if not length or consumed < 0 or consumed > length.value():
        raise Error("range pairs: unrepresentable length or invalid position")
    # The offset fits both ranges, including the one-past-end position.
    return _pair_window[T, project](left + consumed, right + consumed, length.value() - consumed)


def _remaining_view[T: Copyable & Deinitable, o: ImmOrigin](
    var cursor: _SpanCursor[T, o]
) -> _SpanView[T, o] where _TrivialArrayElement[T]:
    """A span cursor already holds exactly the unread domain."""
    return cursor^._into_view()


def _remaining_view[V: _IndexedView](var cursor: _IndexedCursor[V]) -> _Reindexed[V, _Stride]:
    """Transfer the owner and restrict subsequent transformations to unread positions."""
    var unread = _Stride(cursor.position, cursor._remaining_count().value(), 1)
    return _Reindexed(cursor^._into_owner(), unread^)


def _slice_unchecked[V: _IndexedView](
    var source: V, start: Int, stop: Int, step: Int
) -> _Reindexed[V, _Stride]:
    return _Reindexed(source^, _window_unchecked(start, stop, step))


def _reverse[V: _IndexedView](var source: V) -> _Reindexed[V, _Stride]:
    var n = len(source)
    return _Reindexed(source^, _Stride(n - 1, n, -1))


@fieldwise_init
struct _Repetitions[each: Bool](_IndexedView, _HasIntFacts):
    comptime Element = Int
    var count: Int
    var divisor: Int

    def __len__(self) -> Int:
        return self.count

    def _int_facts(self) -> _IntFacts:
        if self.count == 0:
            return _IntFacts.unknown()
        comptime if Self.each:
            return _IntFacts.endpoints(0, self._read(self.count - 1), self.divisor == 1)
        else:
            if self.count <= self.divisor or self.divisor == 1:
                return _IntFacts.endpoints(0, self._read(self.count - 1), self.count <= self.divisor)
            return _IntFacts(.unknown, False, 0, self.divisor - 1)

    @inline(.always)
    def _read(self, index: Int) -> Int:
        comptime if Self.each:
            return index // self.divisor
        else:
            return index % self.divisor


def _repeat_unchecked[each: Bool, V: _IndexedView](
    var source: V, times: Int
) -> _Reindexed[V, _Repetitions[each]]:
    var n = len(source)
    # Only empty domains can have a zero divisor, and they admit no reads.
    var positions = _Repetitions[each](n * times, times if each else n)
    return _Reindexed(source^, positions^)


def _repeat[each: Bool, V: _IndexedView](
    var source: V, times: Int
) raises -> _Reindexed[V, _Repetitions[each]]:
    if times < 0 or (times > 0 and len(source) > Int.max // times):
        raise Error("invalid indexed repetition count")
    return _repeat_unchecked[each](source^, times)


def _gather_view[V: _IndexedView, I: _IndexedView](
    var source: V, var positions: I
) raises -> _Reindexed[V, I, True] where I.Element == Int:
    # A loose bound cannot reject a gather. Check the actual positions
    # whenever the whole interval cannot be proved valid.
    var bounds = _facts(positions)
    if bounds.lower < 0 or bounds.upper >= len(source):
        for i in range(len(positions)):
            var index = _int_at(positions, i)
            if not _in_domain(index, len(source)):
                raise Error("gather index outside source")
    return _Reindexed[V, I, True](source^, positions^)


def _gather[V: _IndexedView, o: ImmOrigin](
    var source: V, indices: Span[Int, o]
) raises -> _Reindexed[V, _SpanView[Int, o], True]:
    return _gather_view(source^, _SpanView(indices))
