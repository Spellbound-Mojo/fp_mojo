"""Composition of finite, independently readable domains.

Only explicitly independent operations belong here. Their types enforce
ownership and effects, but cannot establish purity. Ordinary lazy pipelines
continue to use the ordered callback and traversal drivers.
"""
from std.builtin.rebind import downcast, rebind_var
from std.iter import iter
from std.math import ceildiv
from std.os import abort
from fp._internal.native_collections import _TrivialArrayElement
from fp.callables.protocols import Unary
from fp.callables._receiver import _unary_shared_as
from fp.callables._transforms import _Pair
from ._advance import _remaining_count, _shorter
from ._sources import (
    _PackView, _IndexedCursor, _IndexedView, _SpanCursor, _SpanView, _check_slice, _in_domain,
)
from ._properties import (
    _NativeScalar, _ScalarDType, _HasIntFacts, _IntFacts, _stride_facts, _FactInteger, _TransfersIntFacts,
)
from ._view_facts import _facts, _int_at


def _forget[V: _IndexedView, S: Movable & Deinitable](source: V, operands: S) -> _IntFacts:
    return _IntFacts.unknown()


trait _PairedPacks(_IndexedView):
    """Load two scalar packs and immediately consume their logical pairs.

    A pair is not a SIMD element. Only its scalar projection can be
    exposed to consumers as an ordinary pack.
    """
    def _can_pack(self) -> Bool:
        ...

    def _project_pack[
        w: SIMDLength, dtype: DType, A: Movable & Deinitable, T: Movable & Deinitable,
        S: Movable & Deinitable, apply: def(S, var A) thin -> T,
    ](self, first: Int, operands: S) -> SIMD[dtype, w]:
        ...


@fieldwise_init
struct _Pointwise[
    V: _IndexedView, T: Movable & Deinitable, S: Movable & Deinitable,
    apply: def(S, var V.Element) thin -> T,
    derive: def(V, S) thin -> _IntFacts = _forget[V, S],
](
    _IndexedView, _HasIntFacts, Copyable where conforms_to(V, Copyable) and conforms_to(S, Copyable),
    _PackView where _NativeScalar[T] and (
        (conforms_to(V, _PackView) and _NativeScalar[V.Element]) or conforms_to(V, _PairedPacks)
    ),
):
    """Transform one source value at the same position, borrowing the operands."""
    comptime Element = Self.T
    var source: Self.V
    var operands: Self.S

    @inline(.always)
    def _can_pack(self) -> Bool:
        comptime if conforms_to(Self.V, _PairedPacks):
            return rebind[downcast[Self.V, _PairedPacks]](self.source)._can_pack()
        else:
            return rebind[downcast[Self.V, _PackView]](self.source)._can_pack()

    @inline(.always)
    def _read_pack[w: SIMDLength, dtype: DType](self, first: Int) -> SIMD[dtype, w]:
        # Apply the exact scalar callback only to a complete pack. No
        # assumption that an opaque function accepts a wider argument.
        comptime if conforms_to(Self.V, _PairedPacks):
            ref pair = rebind[downcast[Self.V, _PairedPacks]](self.source)
            return pair._project_pack[w, dtype, Self.V.Element, Self.T, Self.S, Self.apply](
                first, self.operands
            )
        else:
            comptime Input = _ScalarDType[Self.V.Element]
            comptime assert Self.T == Scalar[dtype] and Self.V.Element == Scalar[Input]
            ref src = rebind[downcast[Self.V, _PackView]](self.source)
            var inputs = src._read_pack[w, Input](first)
            var result = SIMD[dtype, w]()
            comptime for i in range(w):
                var x = rebind_var[Self.V.Element](inputs[i])
                result[i] = rebind_var[Scalar[dtype]](Self.apply(self.operands, x^))
            return result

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
def _apply_independent[A: Movable & Deinitable, F: Unary](stage: F, var x: A) -> F.Out:
    # The thin callback ABI names the source element independently of F.Arg.
    # Only explicitly independent stages may be bound here. Neither a shared
    # receiver nor Never implies purity, totality or device compatibility.
    comptime assert A == F.Arg, "indexed stage requires the exact source element"
    comptime assert F.Error == Never, "indexed stage must be non-raising"
    return _unary_shared_as[Never](stage, rebind_var[F.Arg](x^))


def _unary_facts[V: _IndexedView, F: Unary](source: V, stage: F) -> _IntFacts:
    comptime if _FactInteger[V.Element] and _FactInteger[F.Out] and conforms_to(F, _TransfersIntFacts):
        return rebind[downcast[F, _TransfersIntFacts]](stage)._transfer(_facts(source))
    return _IntFacts.unknown()


comptime _UnaryMap[V: _IndexedView, F: Unary] = _Pointwise[
    V, F.Out, F, _apply_independent[V.Element, F], _unary_facts[V, F],
]


def _map_independent[V: _IndexedView, F: Unary](
    var source: V, var stage: F
) -> _UnaryMap[V, F] where V.Element == F.Arg and F.Error == Never:
    """Promise a total, repeatable, effect-free stage on this stable domain."""
    return _UnaryMap[V, F](source^, stage^)


@inline(.always)
def _map_one[A: Movable & Deinitable, T: Movable & Deinitable,
             project: def(var A) thin -> T](_operands: type_of(None), var x: A) -> T:
    # Plain thin functions carry no runtime operands.
    return project(x^)


comptime _MapView[V: _IndexedView, T: Movable & Deinitable, project: def(var V.Element) thin -> T] = (
    _Pointwise[V, T, type_of(None), _map_one[V.Element, T, project]]
)


@inline(.always)
def _pair_fields[A: Movable & Deinitable, B: Movable & Deinitable](
    var left: A, var right: B,
) -> Tuple[A, B]:
    # Zip stores a thin function. The canonical product stage owns both moves.
    return _Pair[A, B]().call(left^, right^)


@fieldwise_init
struct _ZipView[L: _IndexedView, R: _IndexedView, T: Movable & Deinitable,
                project: def(var L.Element, var R.Element) thin -> T](
    _IndexedView, Copyable where conforms_to(L, Copyable) and conforms_to(R, Copyable),
    _PairedPacks where conforms_to(L, _PackView) and conforms_to(R, _PackView)
        and _NativeScalar[L.Element] and _NativeScalar[R.Element],
):
    comptime Element = Self.T
    var left: Self.L
    var right: Self.R

    @inline(.always)
    def _can_pack(self) -> Bool:
        return (
            rebind[downcast[Self.L, _PackView]](self.left)._can_pack()
            and rebind[downcast[Self.R, _PackView]](self.right)._can_pack()
        )

    @inline(.always)
    def _project_pack[
        w: SIMDLength, dtype: DType, A: Movable & Deinitable, U: Movable & Deinitable,
        S: Movable & Deinitable, apply: def(S, var A) thin -> U,
    ](self, first: Int, operands: S) -> SIMD[dtype, w]:
        comptime assert A == Self.Element and U == Scalar[dtype]
        debug_assert(self._can_pack() and 0 <= first <= len(self) - w)
        ref left = rebind[downcast[Self.L, _PackView]](self.left)
        ref right = rebind[downcast[Self.R, _PackView]](self.right)
        var xs = left._read_pack[w, _ScalarDType[Self.L.Element]](first)
        var ys = right._read_pack[w, _ScalarDType[Self.R.Element]](first)
        var result = SIMD[dtype, w]()
        comptime for i in range(w):
            var pair = Self.project(rebind_var[Self.L.Element](xs[i]), rebind_var[Self.R.Element](ys[i]))
            result[i] = rebind_var[Scalar[dtype]](apply(operands, rebind_var[A](pair^)))
        return result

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
struct _Reindexed[V: _IndexedView, I: _IndexedView, recheck: Bool = False](
    Copyable where conforms_to(V, Copyable) and conforms_to(I, Copyable),
    _IndexedView, _HasIntFacts,
    _PackView where conforms_to(V, _PackView) and I == _Stride and not recheck,
):
    """Use only with positions validated against this source before construction."""
    comptime Element = Self.V.Element
    var source: Self.V
    var positions: Self.I

    @inline(.always)
    def _can_pack(self) -> Bool:
        return rebind[_Stride](self.positions).step == 1 and (
            rebind[downcast[Self.V, _PackView]](self.source)._can_pack()
        )

    @inline(.always)
    def _read_pack[w: SIMDLength, dtype: DType](self, first: Int) -> SIMD[dtype, w]:
        comptime assert Self.I == _Stride and not Self.recheck
        debug_assert(self._can_pack() and first >= 0 and first + w <= len(self))
        ref src = rebind[downcast[Self.V, _PackView]](self.source)
        return src._read_pack[w, dtype](rebind[_Stride](self.positions).start + first)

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
struct _Stride(_IndexedView, _HasIntFacts, Copyable):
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


def _window_unchecked(start: Int, stop: Int, step: Int) -> _Stride:
    return _Stride(start, ceildiv(stop - start, step), step)


def _window(length: Int, start: Int, stop: Int, step: Int) raises -> _Stride:
    """Validate a logical domain without first building an identity view."""
    _check_slice(length, start, stop, step)
    return _window_unchecked(start, stop, step)


def _slice_unchecked[V: _IndexedView](
    var source: V, start: Int, stop: Int, step: Int
) -> _Reindexed[V, _Stride]:
    return _Reindexed(source^, _window_unchecked(start, stop, step))


def _slice[V: _IndexedView](
    var source: V, start: Int, stop: Int, step: Int = 1
) raises -> _Reindexed[V, _Stride]:
    var positions = _window(len(source), start, stop, step)
    return _Reindexed(source^, positions^)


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
