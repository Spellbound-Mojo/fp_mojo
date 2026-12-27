"""Scalar and contiguous CPU traversal of positional selections."""

from std.builtin.rebind import downcast, rebind_var
from fp.algebra import SIMDSumMonoid
from ._queries import _Query, _SelectionStrategy
from ._selection_count import _selection_count
from ._selection_plan import _Membership
from ._selection import _SelectionRule
from ._exact_addition import _contribution
from ._packs import _MaxPackWidth
from ._sources import _ContiguousView, _IndexedView, _SpanView
from ._selection_views import _Selection
from ._view_terminals import _indexed_combine


@inline(.always)
def _prefix[gap: Int, w: SIMDLength](
    var x: SIMD[DType.int64, w]
) -> SIMD[DType.int64, w]:
    # All lanes read the previous stage. Only disjoint intervals are added.
    comptime if gap < w:
        var previous = x
        comptime for i in range(gap, w):
            x[i] += previous[i - gap]
        return _prefix[2 * gap](x)
    else:
        return x


@fieldwise_init
struct _Batch[dtype: DType, w: SIMDLength](Movable):
    """Keep original values until the consumer decides whether to project."""
    var inputs: SIMD[Self.dtype, Self.w]
    var mask: SIMD[DType.bool, Self.w]


@inline(.always)
def _load_one[V: _IndexedView, dtype: DType](view: V, first: Int) -> Scalar[dtype]:
    # Each query constructor verifies the view produces this exact type.
    return rebind_var[Scalar[dtype]](view._read(first))


@inline(.always)
def _load[w: SIMDLength, V: _IndexedView, dtype: DType](
    view: V, first: Int
) -> SIMD[dtype, w]:
    comptime if conforms_to(V, _ContiguousView):
        return rebind[downcast[V, _ContiguousView]](view)._read_pack[w, dtype](first)
    else:
        comptime assert w == 1
        return _load_one[V, dtype](view, first)


struct _Batches[w: SIMDLength, V: _IndexedView, R: _SelectionRule](_SelectionStrategy):
    """Traverse scalar or contiguous inputs using one statically bound load."""
    comptime Source = Self.V
    comptime Rule = Self.R
    comptime Positions = _Selection[Self.V, Self.R]
    comptime Item = Scalar[Self.R.Input]

    @staticmethod
    @inline(.always)
    def count(positions: Self.Positions, plan: _Membership) -> Int:
        return _selection_count[Self](positions, plan)

    # Visit the complete packs first and at most one padded pack last.
    # Scalar loads have no tail. Separating the loops keeps the padding
    # mask out of full-width comparisons and reductions.
    comptime _passes = 1 if Self.w == 1 else 2

    @staticmethod
    def length[full_only: Bool](positions: Self.Positions) -> Int:
        var n = len(positions)
        comptime if full_only:
            return n // Self.w
        else:
            return n // Self.w + Int(n % Self.w != 0)

    @staticmethod
    @inline(.always)
    def _indices[complete: Bool](positions: Self.Positions) -> type_of(range(0, 0)):
        var full = Self.length[True](positions)
        comptime if complete:
            return range(0, full)
        else:
            return range(full, Self.length[False](positions))

    @staticmethod
    @inline(.always)
    def _pack[accepted: Bool, complete: Bool](
        positions: Self.Positions, index: Int
    ) -> _Batch[Self.R.Input, Self.w]:
        var first = index * Self.w
        var count = Self.w
        comptime if not complete and Self.w > 1:
            count = min(Self.w, len(positions) - first)
        var inputs = SIMD[Self.R.Input, Self.w]()
        if count == Self.w:
            inputs = _load[Self.w, Self.V, Self.R.Input](positions.source, first)
        else:
            for lane in range(count):
                inputs[lane] = _load_one[Self.V, Self.R.Input](positions.source, first + lane)
        var matches = positions.operands.matches(inputs)
        comptime if not accepted:
            matches = ~matches
        # Even a rejection search must ignore padding. Invert first.
        for lane in range(count, Self.w):
            matches[lane] = False
        return _Batch(inputs, matches)

    @staticmethod
    def weights[rank: Bool, complete: Bool = False](
        positions: Self.Positions
    ) -> _Weights[
        rank, complete, Self.w, Self.V, Self.R, origin_of(positions)
    ]:
        return _Weights[rank, complete, Self.w, Self.V, Self.R, origin_of(positions)](
            Pointer(to=positions)
        )

    @staticmethod
    def reduce[rank: Bool](positions: Self.Positions) -> Int64:
        comptime Sum = SIMDSumMonoid[DType.int64, Self.w]
        var body = Self.weights[rank, True](positions)
        var result = _indexed_combine[Sum](body)
        comptime if Self.w > 1:
            var padded = Self.weights[rank](positions)
            for i in Self._indices[False](positions):
                result = Sum.combine(result, padded._read(i))
        return result.reduce_add()

    @staticmethod
    def first[accepted: Bool](positions: Self.Positions) -> Optional[Self.Item]:
        comptime for part in range(Self._passes):
            comptime complete = part == 0
            for i in Self._indices[complete](positions):
                var batch = Self._pack[accepted, complete](positions, i)
                if batch.mask.reduce_or():
                    comptime for lane in range(Self.w):
                        if batch.mask[lane]:
                            return Optional(batch.inputs[lane])
        return None

    @staticmethod
    def scan(positions: Self.Positions, mut output: List[Int64]) -> Int64:
        var carry = Int64(0)
        comptime for part in range(Self._passes):
            comptime complete = part == 0
            var weights = Self.weights[False, complete](positions)
            for i in Self._indices[complete](positions):
                var block = _prefix[1](weights._read(i)) + carry
                carry = block[Self.w - 1]
                var first = i * Self.w
                comptime if complete:
                    # The query checked space for every real position.
                    output.unsafe_ptr().unsafe_store(first, block)
                else:
                    for j in range(first, len(positions)):
                        output[j] = block[j - first]
        return carry

    @staticmethod
    def compact(positions: Self.Positions, mut output: List[Scalar[Self.R.Output]]) -> Int:
        var count = 0
        comptime for part in range(Self._passes):
            comptime complete = part == 0
            for i in Self._indices[complete](positions):
                var pack = Self._pack[True, complete](positions, i)
                var mask = pack.mask
                if not mask.reduce_or():
                    continue
                var x = positions.operands.projected(pack.inputs, mask)
                if mask.reduce_and():
                    # A padded lane cannot pass. count <= i * w and this pack
                    # is complete, so all lanes fit the validated output.
                    output.unsafe_ptr().unsafe_store(count, x)
                    count += Self.w
                else:
                    comptime for lane in range(Self.w):
                        if mask[lane]:
                            output[count] = x[lane]
                            count += 1
        return count


@fieldwise_init
struct _Weights[
    rank: Bool, complete: Bool, w: SIMDLength, V: _IndexedView, R: _SelectionRule,
    o: ImmOrigin,
](_IndexedView):
    """Borrow the selection for a reduction, including a move-only source."""
    comptime Element = SIMD[DType.int64, Self.w]
    comptime Strategy = _Batches[Self.w, Self.V, Self.R]
    var positions: Pointer[Self.Strategy.Positions, Self.o]

    def __len__(self) -> Int:
        return Self.Strategy.length[Self.complete](self.positions[])

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        var batch = Self.Strategy._pack[True, Self.complete](self.positions[], index)
        return _contribution[Self.rank](self.positions[].operands, batch.inputs, batch.mask)


comptime _Scalar[V: _IndexedView, R: _SelectionRule] = (
    _Query[_Batches[1, V, R]]
)


def _scalar[V: _IndexedView, T: Movable & Deinitable, R: _SelectionRule](
    var positions: _Selection[V, R, T]
) -> _Scalar[V, R] where V.Element == Scalar[R.Input] and T == Scalar[R.Output]:
    """Read one input at a time from any compatible indexed producer."""
    comptime Query = _Scalar[V, R]
    return Query(rebind_var[Query.Positions](positions^))


comptime _Packed[w: SIMDLength, o: ImmOrigin, R: _SelectionRule] = (
    _Query[_Batches[w, _SpanView[Scalar[R.Input], o], R]]
)


def _packed[
    w: SIMDLength, dtype: DType, o: ImmOrigin, T: Movable & Deinitable, R: _SelectionRule,
](
    var positions: _Selection[_SpanView[Scalar[dtype], o], R, T]
) -> _Packed[w, o, R] where dtype == R.Input and T == Scalar[R.Output]:
    """Only span-backed selections have the storage required for a wide load."""
    # Infer native input/output types independently, as in _cpu. Restating
    # their checked equalities preserves origins without numeric conversion.
    comptime assert 1 <= w <= _MaxPackWidth, "masked width must be in 1 through 16"
    comptime Packs = _Packed[w, o, R]
    return Packs(rebind_var[Packs.S.Positions](positions^))
