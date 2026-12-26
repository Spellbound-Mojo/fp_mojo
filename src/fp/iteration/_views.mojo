"""Composition of finite, independently readable domains.

Only explicitly independent operations belong here. Their types enforce
ownership and effects, but cannot establish purity. Ordinary lazy pipelines
continue to use the ordered callback and traversal drivers.
"""
from std.builtin.rebind import downcast, rebind_var
from std.iter import iter
from std.math import ceildiv
from std.os import abort
from std.collections import Array
from fp._internal.native_collections import _TrivialArrayElement, _read_array
from ._advance import _remaining_count, _shorter
from ._selection import _LaneOp, _SelectionRule
from ._sources import (
    _ContiguousView, _IndexedCursor, _IndexedView, _SpanCursor, _SpanView, _check_slice, _in_domain,
    _load_span,
)
from ._properties import _FactInteger, _HasIntFacts, _IntFacts, _as_int, _inspect_ints, _stride_facts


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
def _int_at[V: _IndexedView](view: V, index: Int) -> Int:
    # Preserve the native element at the view boundary. Only the
    # comparisons and proofs use its lossless native Int representation.
    return _as_int(view._read(index))


@inline(.always)
def _facts[V: _IndexedView](view: V) -> _IntFacts:
    # No data access or probing of arbitrary element callbacks.
    comptime if _FactInteger[V.Element] and conforms_to(V, _HasIntFacts):
        return rebind[downcast[V, _HasIntFacts]](view)._int_facts()
    else:
        return _IntFacts.unknown()


def _forget[V: _IndexedView, S: Movable & Deinitable](source: V, operands: S) -> _IntFacts:
    return _IntFacts.unknown()


@fieldwise_init
struct _Pointwise[
    V: _IndexedView, T: Movable & Deinitable, S: Movable & Deinitable,
    apply: def(S, var V.Element) thin -> T,
    derive: def(V, S) thin -> _IntFacts = _forget[V, S],
](_IndexedView, _HasIntFacts, Copyable where conforms_to(V, Copyable) and conforms_to(S, Copyable)):
    """Transform one source value at the same position, borrowing the operands."""
    comptime Element = Self.T
    var source: Self.V
    var operands: Self.S

    def _int_facts(self) -> _IntFacts:
        return Self.derive(self.source, self.operands)

    def __init__(out self, var source: Self.V) where Self.S == type_of(None):
        self.source = source^
        self.operands = rebind_var[Self.S](None)

    def __len__(self) -> Int:
        return len(self.source)

    def at(self, index: Int) -> Optional[Self.Element]:
        # A gather can become invalid even inside its original domain.
        # Preserve its absence separately from an absent transformed value.
        var item = self.source.at(index)
        if not item:
            return None
        return Optional(Self.apply(self.operands, item.unsafe_take()))

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        return Self.apply(self.operands, self.source._read(index))


@inline(.always)
def _map_one[A: Movable & Deinitable, T: Movable & Deinitable,
             project: def(var A) thin -> T](_operands: type_of(None), var x: A) -> T:
    # Plain thin functions carry no runtime operands.
    return project(x^)


comptime _MapView[V: _IndexedView, T: Movable & Deinitable, project: def(var V.Element) thin -> T] = (
    _Pointwise[V, T, type_of(None), _map_one[V.Element, T, project]]
)


@inline(.always)
def _lane_one[A: Movable & Deinitable, F: _LaneOp](op: F, var x: A) -> Scalar[F.Output]:
    return op(rebind_var[Scalar[F.Input]](x^))


def _lane_facts[V: _IndexedView, F: _LaneOp](source: V, op: F) -> _IntFacts:
    return op._transfer(_facts(source))


comptime _LaneMap[V: _IndexedView, F: _LaneOp] = _Pointwise[
    V, Scalar[F.Output], F, _lane_one[V.Element, F], _lane_facts[V, F]
]


def _map_lanes[V: _IndexedView, F: _LaneOp](
    var source: V, var op: F
) -> _LaneMap[V, F] where (
    F.Total and V.Element == Scalar[F.Input]
    and _FactInteger[V.Element] and _FactInteger[Scalar[F.Output]]
):
    """Bind evaluation and its proof together. Arbitrary maps forget all facts."""
    return _LaneMap[V, F](source^, op^)


@inline(.always)
def _select_one[A: Movable & Deinitable, B: Movable & Deinitable, R: _SelectionRule](
    rule: R, var x: A
) -> Optional[B]:
    # Keep native input and output types in the thin function signature.
    # Mojo 1.3 cannot infer R through an associated return dtype here.
    # The checked constructor proves both exact equalities; no conversion.
    var value = rebind_var[Scalar[R.Input]](x^)
    return rebind_var[Optional[B]](rule.selected(value))


comptime _Selection[
    V: _IndexedView, R: _SelectionRule, T: Movable & Deinitable = Scalar[R.Output],
] = (
    _Pointwise[V, Optional[T], R, _select_one[V.Element, T, R]]
)


def _select[V: _IndexedView, R: _SelectionRule](
    var source: V, var rule: R
) -> _Selection[V, R] where V.Element == Scalar[R.Input]:
    """One optional result per input position. Only compact discards positions."""
    return _Selection[V, R](source^, rule^)


@fieldwise_init
struct _ZipView[L: _IndexedView, R: _IndexedView, T: Movable & Deinitable,
                project: def(var L.Element, var R.Element) thin -> T](_IndexedView):
    comptime Element = Self.T
    var left: Self.L
    var right: Self.R

    def __len__(self) -> Int:
        return min(len(self.left), len(self.right))

    def at(self, index: Int) -> Optional[Self.Element]:
        if not _in_domain(index, len(self)):
            return None
        var left = self.left.at(index)
        if not left:
            return None
        var right = self.right.at(index)
        if not right:
            return None
        return Optional(Self.project(left.unsafe_take(), right.unsafe_take()))

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        var left = self.left._read(index)
        return Self.project(left^, self.right._read(index))


@fieldwise_init
struct _Reindexed[V: _IndexedView, I: _IndexedView, recheck: Bool = False](_IndexedView, _HasIntFacts):
    """Use only with positions validated against this source before construction."""
    comptime Element = Self.V.Element
    var source: Self.V
    var positions: Self.I

    def __len__(self) -> Int:
        return len(self.positions)

    def _int_facts(self) -> _IntFacts:
        return _facts(self.source).reindexed(_facts(self.positions), len(self.source))

    def at(self, index: Int) -> Optional[Self.Element]:
        # A gather can itself supply another gather's positions.
        var position = self.positions.at(index)
        if not position:
            return None
        return self.source.at(rebind_var[Int](position.unsafe_take()))

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        comptime assert Self.I.Element == Int
        var position = _int_at(self.positions, index)
        # A read-only Span does not freeze its List owner. A stale gather
        # must never forward an invalid position to an unchecked read.
        # Generated strides and repetitions need no dynamic check.
        comptime if Self.recheck:
            if not _in_domain(position, len(self.source)):
                abort("gather position changed after validation")
        return self.source._read(position)


@fieldwise_init
struct _Stride(_IndexedView, _HasIntFacts):
    """A checked range or a sequence of positions within a larger domain."""
    comptime Element = Int
    var start: Int
    var count: Int
    var step: Int

    def __len__(self) -> Int:
        return self.count

    def _int_facts(self) -> _IntFacts:
        return _stride_facts(self.start, self.count, self.step)

    @inline(.always)
    def _read(self, index: Int) -> Int:
        return self.start + index * self.step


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
    var count = ceildiv(stop - start, step)
    return _Reindexed(source^, _Stride(start, count, step))


def _slice[V: _IndexedView](
    var source: V, start: Int, stop: Int, step: Int = 1
) raises -> _Reindexed[V, _Stride]:
    _check_slice(len(source), start, stop, step)
    return _slice_unchecked(source^, start, stop, step)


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


struct _IntegerProfile[dtype: DType](_ContiguousView, _HasIntFacts) where _FactInteger[Scalar[dtype]]:
    """Own the inspected values for repeated queries without a mutable alias."""
    comptime Element = Scalar[Self.dtype]
    var _items: List[Self.Element]
    var _observed: _IntFacts

    def __init__(out self, var items: List[Self.Element]):
        # A read-only Span cannot prevent writes through its List owner.
        # Move the owner and never expose a mutation through this view.
        self._observed = _inspect_ints(Span(items))
        self._items = items^

    def __len__(self) -> Int:
        return len(self._items)

    @inline(.always)
    def _read_pack[w: SIMDLength, kind: DType](self, first: Int) -> SIMD[kind, w]:
        return _load_span[w, kind](Span(self._items), first)

    def _read(self, index: Int) -> Self.Element:
        return self._items[index]

    def _int_facts(self) -> _IntFacts:
        return self._observed.copy()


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
