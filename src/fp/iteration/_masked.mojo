"""Shared consumers of positional selections with explicit scalar or wide loads."""

from std.builtin.rebind import rebind_var
from fp.algebra import SIMDSumMonoid
from ._selection import _Below, _SelectionRule, _below_rule, _check_selection_type
from ._sources import _IndexedView, _SpanCursor, _SpanView
from ._views import _Selection, _remaining_view, _select
from ._view_terminals import _indexed_combine


def _check_length[dtype: DType](n: Int64) raises:
    _check_selection_type[dtype]()
    # Each projection stays in the source type. At the two limits,
    # 2**32 * Int32.min and 2**31 * UInt32.max both fit in Int64.
    comptime limit = Int64(1) << 31 if dtype == .uint32 else Int64(1) << 32
    if n > limit:
        raise Error("too many inputs for exact masked addition")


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
def _load_one[V: _IndexedView, dtype: DType](view: V, first: Int) -> _Batch[dtype, 1]:
    # The scalar constructor verifies that the view produces this exact type.
    return _Batch(rebind_var[Scalar[dtype]](view._read(first)), Scalar[DType.bool](True))


@inline(.always)
def _load_span[w: SIMDLength, dtype: DType, o: ImmOrigin](
    view: _SpanView[Scalar[dtype], o], first: Int
) -> _Batch[dtype, w]:
    var x = SIMD[dtype, w]()
    var valid = SIMD[DType.bool, w](fill=True)
    if 0 <= first <= len(view) - w:
        # Only complete packs may load from this live span, with scalar alignment.
        x = view.items.unsafe_ptr().unsafe_load[width=w](first)
    else:
        valid = SIMD[DType.bool, w]()
        for i in range(first, len(view)):
            x[i - first] = view._read(i)
            valid[i - first] = True
    return _Batch(x, valid)


struct _Masked[
    w: SIMDLength, V: _IndexedView, R: _SelectionRule,
    load: def(V, Int) thin -> _Batch[R.dtype, w],
](Sized, Movable):
    """Query a selection without copying the source or assuming a storage layout."""
    comptime dtype = Self.R.dtype
    comptime Item = Scalar[Self.dtype]
    comptime Positions = _Selection[Self.V, Self.R]
    var positions: Self.Positions

    def __init__(out self, var positions: Self.Positions):
        comptime assert 1 <= Self.w <= 16, "masked width must be in 1 through 16"
        self.positions = positions^

    def __len__(self) -> Int:
        var n = len(self.positions)
        return n // Self.w + Int(n % Self.w != 0)

    def _into_positions(deinit self) -> Self.Positions:
        return self.positions^

    @inline(.always)
    def _pack(self, index: Int) -> _Batch[Self.dtype, Self.w]:
        var batch = Self.load(self.positions.source, index * Self.w)
        # Compare once after the full and tail load paths merge. Neither a
        # rejected value nor a missing lane can become a selected zero.
        batch.mask &= self.positions.operands.matches(batch.inputs)
        return batch^

    def _weights[rank: Bool](self) -> _Weights[
        rank, Self.w, Self.V, Self.R, Self.load, origin_of(self)
    ]:
        return _Weights[rank, Self.w, Self.V, Self.R, Self.load, origin_of(self)](
            Pointer(to=self)
        )

    def _sum[rank: Bool](self) -> Int64:
        comptime Sum = SIMDSumMonoid[DType.int64, Self.w]
        return _indexed_combine[Sum](self._weights[rank]()).reduce_add()

    def total(self) raises -> Int64:
        _check_length[Self.dtype](Int64(len(self.positions)))
        return self._sum[False]()

    def count(self) -> Int:
        # Every unit-weight partial sum is bounded by the input length.
        return Int(self._sum[True]())

    def _first[accepted: Bool](self) -> Optional[Self.Item]:
        for i in range(len(self)):
            var batch = self._pack(i)
            var mask = batch.mask
            comptime if not accepted:
                mask = ~mask
            if mask.reduce_or():
                comptime for lane in range(Self.w):
                    if mask[lane]:
                        # Inverting a tail mask marks its first missing lane.
                        if i * Self.w + lane == len(self.positions):
                            return None
                        return Optional(batch.inputs[lane])
        return None

    def find(self) -> Optional[Self.Item]:
        var first = self._first[True]()
        if not first:
            return None
        return Optional(self.positions.operands.project(first.unsafe_take()))

    def any(self) -> Bool:
        return Bool(self._first[True]())

    def all(self) -> Bool:
        return not self._first[False]()

    def _require_space(self, size: Int) raises:
        if size < len(self.positions):
            raise Error("masked output needs space for every input")

    def scan(self, mut output: List[Int64]) raises -> Int64:
        """Emit one inclusive prefix per input, carrying across pack boundaries."""
        _check_length[Self.dtype](Int64(len(self.positions)))
        self._require_space(len(output))
        var weights = self._weights[False]()
        var carry = Int64(0)
        for i in range(len(self)):
            var block = _prefix[1](weights._read(i)) + carry
            carry = block[Self.w - 1]
            var first = i * Self.w
            if len(self.positions) - first >= Self.w:
                # Checked once before traversal. Only complete packs reach here.
                output.unsafe_ptr().unsafe_store(first, block)
            else:
                for j in range(first, len(self.positions)):
                    output[j] = block[j - first]
        return carry

    def compact(self, mut output: List[Self.Item]) raises -> Int:
        """Write selected inputs in order. Leave all later positions untouched."""
        self._require_space(len(output))
        var count = 0
        for i in range(len(self)):
            var pack = self._pack(i)
            var mask = pack.mask
            if not mask.reduce_or():
                continue
            var x = self.positions.operands.projected(pack.inputs, mask)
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
    rank: Bool, w: SIMDLength, V: _IndexedView, R: _SelectionRule,
    load: def(V, Int) thin -> _Batch[R.dtype, w], o: ImmOrigin,
](_IndexedView):
    """Borrow the query for a reduction, including when the source is move-only."""
    comptime Element = SIMD[DType.int64, Self.w]
    var query: Pointer[_Masked[Self.w, Self.V, Self.R, Self.load], Self.o]

    def __len__(self) -> Int:
        return len(self.query[])

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        var batch = self.query[]._pack(index)
        return self.query[].positions.operands.contribution[Self.rank](batch.inputs, batch.mask)


def _scalar[V: _IndexedView, R: _SelectionRule](
    var positions: _Selection[V, R]
) -> _Masked[1, V, R, _load_one[V, R.dtype]] where V.Element == Scalar[R.dtype]:
    """Read one input at a time from any compatible indexed producer."""
    return _Masked[1, V, R, _load_one[V, R.dtype]](positions^)


comptime _Packed[w: SIMDLength, o: ImmOrigin, R: _SelectionRule] = (
    _Masked[w, _SpanView[Scalar[R.dtype], o], R, _load_span[w, R.dtype, o]]
)


def _packed[w: SIMDLength, dtype: DType, o: ImmOrigin, R: _SelectionRule](
    var positions: _Selection[_SpanView[Scalar[dtype], o], R]
) -> _Packed[w, o, R] where dtype == R.dtype:
    """Only span-backed selections have the storage required for a wide load."""
    # Infer the span dtype independently. Mojo 1.3 needs its equality with
    # the rule's dtype restated when moving the view across this boundary.
    comptime Packs = _Packed[w, o, R]
    return Packs(rebind_var[Packs.Positions](positions^))


def _below[w: SIMDLength, o: ImmOrigin](
    var source: _SpanCursor[Int32, o], upper: Int32
) -> _Packed[w, o, _Below]:
    """Consume the cursor and retain its unread borrow for a pure comparison."""
    return _packed[w](_select(_remaining_view(source^), _below_rule(upper)))


def _masked[w: SIMDLength, o: ImmOrigin](
    items: Span[Int32, o], upper: Int32
) -> _Packed[w, o, _Below]:
    return _below[w](_SpanCursor(items), upper)
