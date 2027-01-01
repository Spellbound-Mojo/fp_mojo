"""Composition of finite, independently readable domains.

Only explicitly independent operations belong here. Their types enforce
ownership and effects, but cannot establish purity. Ordinary lazy pipelines
continue to use the ordered callback and traversal drivers.
"""
from std.builtin.rebind import downcast, rebind_var
from std.math import ceildiv
from std.os import abort
from fp.callables._static import _DeviceValue, _ScalarFields
from fp.callables.protocols import Unary
from fp.callables._receiver import _unary_shared_as
from fp.callables._transforms import _Pair
from ._sources import (
    _PackView, _IndexedView, _check_slice, _in_domain,
)
from ._properties import (
    _NativeScalar, _ScalarDType, _HasIntFacts, _IntFacts, _stride_facts, _FactInteger, _TransfersIntFacts, _forget,
)
from ._view_facts import _facts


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
    _ScalarFields where conforms_to(V, _ScalarFields) and _DeviceValue[S],
    _IndexedView, _HasIntFacts, Copyable where conforms_to(V, Copyable) and conforms_to(S, Copyable),
    _PackView where _NativeScalar[T] and (
        (conforms_to(V, _PackView) and _NativeScalar[V.Element]) or conforms_to(V, _PairedPacks)
    ),
):
    """Transform one source value at the same position, borrowing the operands."""
    comptime Element = Self.T
    var source: Self.V
    var operands: Self.S

    def _parts(deinit self) -> Tuple[Self.V, Self.S]:
        return (self.source^, self.operands^)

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
def _pair_fields[A: Movable & Deinitable, B: Movable & Deinitable](
    var left: A, var right: B,
) -> Tuple[A, B]:
    # Zip stores a thin function. The canonical product stage owns both moves.
    return _Pair[A, B]().call(left^, right^)


@fieldwise_init
struct _Joined[L: _IndexedView, R: _IndexedView, chain: Bool](
    _IndexedView, Copyable where conforms_to(L, Copyable) and conforms_to(R, Copyable),
    _ScalarFields where conforms_to(L, _ScalarFields) and conforms_to(R, _ScalarFields),
):
    # The binder checks the combined extent once. Padding uses the view's
    # existing checked lookup, so absence never reads an invalid position.
    comptime Element = Self.L.Element if Self.chain else Tuple[Optional[Self.L.Element], Optional[Self.R.Element]]
    var left: Self.L
    var right: Self.R

    def __len__(self) -> Int:
        comptime if Self.chain:
            return len(self.left) + len(self.right)
        else:
            return max(len(self.left), len(self.right))

    @inline(.always)
    def _read(self, i: Int) -> Self.Element:
        comptime if Self.chain:
            comptime assert Self.L.Element == Self.R.Element, "chained inputs must agree on the element type"
            var n = len(self.left)
            if i < n:
                return rebind_var[Self.Element](self.left._read(i))
            return rebind_var[Self.Element](self.right._read(i - n))
        else:
            return rebind_var[Self.Element]((self.left.at(i), self.right.at(i)))


@fieldwise_init
struct _ZipView[L: _IndexedView, R: _IndexedView, T: Movable & Deinitable,
                project: def(var L.Element, var R.Element) thin -> T](
    _ScalarFields where conforms_to(L, _ScalarFields) and conforms_to(R, _ScalarFields),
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
    _ScalarFields where conforms_to(V, _ScalarFields) and conforms_to(I, _ScalarFields),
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
        return self.source.at(Self._position(position.unsafe_take()))

    @staticmethod
    @inline(.always)
    def _position(var value: Self.I.Element) -> Int:
        # Native permutation buffers use fixed-width positions. Their
        # producer validates the extent before constructing this view.
        comptime if Self.I.Element == Int64:
            return Int(rebind_var[Int64](value^))
        else:
            comptime assert Self.I.Element == Int
            return rebind_var[Int](value^)

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        var position = Self._position(self.positions._read(index))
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

    def inside(self, outer: Self) -> Self:
        # Both windows have been checked against their own domains.
        # Avoid computing an unused start or an overflowing singleton step.
        return Self(outer._read(self.start) if self.count else 0, self.count,
                    outer.step * self.step if self.count > 1 else 1)

    def stop(self) -> Int:
        return self._read(self.count - 1) + 1 if self.count else 0

    def _int_facts(self) -> _IntFacts:
        return _stride_facts(self.start, self.count, self.step)

    @inline(.always)
    def _read(self, index: Int) -> Int:
        return self.start + index * self.step


def _window_unchecked(start: Int, stop: Int, step: Int) -> _Stride:
    return _Stride(start, ceildiv(stop - start, step), step)


def _window(length: Int, start: Int, stop: Int, step: Int) raises -> _Stride:
    """Validate a logical domain without first building an identity view."""
    _check_slice(length, start, stop, step)
    return _window_unchecked(start, stop, step)


def _slice[V: _IndexedView](
    var source: V, start: Int, stop: Int, step: Int = 1
) raises -> _Reindexed[V, _Stride]:
    var positions = _window(len(source), start, stop, step)
    return _Reindexed(source^, positions^)
