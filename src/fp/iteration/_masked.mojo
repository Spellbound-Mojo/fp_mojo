"""Independent, exact integer operations over a bounded borrowed input."""

from fp.algebra import SIMDSumMonoid
from ._views import _IndexedView
from ._view_terminals import _indexed_combine


@inline(.always)
def _selected[w: SIMDLength](
    x: SIMD[DType.int32, w], upper: Int32
) -> SIMD[DType.bool, w]:
    return x.lt(upper)


@inline(.always)
def _term[rank: Bool, w: SIMDLength](
    x: SIMD[DType.int32, w], upper: Int32
) -> SIMD[DType.int64, w]:
    # The same mask supplies values for sums and unit contributions for ranks.
    var mask = _selected(x, upper)
    comptime if rank:
        return mask.cast[DType.int64]()
    else:
        return mask.select(x.cast[DType.int64](), 0)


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


def _lane_sum[w: SIMDLength, V: _IndexedView](
    view: V
) -> Int64 where V.Element == SIMD[DType.int64, w]:
    return _indexed_combine[SIMDSumMonoid[DType.int64, w]](view).reduce_add()


struct _Masked[w: SIMDLength, o: ImmOrigin](_IndexedView, Copyable):
    """Each position contributes one pack. The final pack may contain zero padding."""
    comptime Element = SIMD[DType.int64, Self.w]
    var items: Span[Int32, Self.o]
    var upper: Int32

    def __init__(out self, items: Span[Int32, Self.o], upper: Int32) raises:
        comptime assert 1 <= Self.w <= 16, "masked width must be in 1 through 16"
        # Even 2**32 copies of Int32.min fit in Int64. This also bounds
        # every partial sum, including sums after reassociation.
        if Int64(len(items)) > 1 << 32:
            raise Error("too many inputs for exact masked addition")
        self.items = items
        self.upper = upper

    def __len__(self) -> Int:
        var n = len(self.items)
        return n // Self.w + Int(n % Self.w != 0)

    @inline(.always)
    def _values(self, index: Int) -> SIMD[DType.int32, Self.w]:
        var first = index * Self.w
        # The upper bound itself always fails the strict comparison.
        var x = SIMD[DType.int32, Self.w](self.upper)
        if 0 <= first <= len(self.items) - Self.w:
            # A complete pack lies in this live span, with only scalar alignment.
            x = self.items.unsafe_ptr().unsafe_load[width=Self.w](first)
        else:
            for i in range(first, len(self.items)):
                x[i - first] = self.items[i]
        return x

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        return _term[False](self._values(index), self.upper)

    def total(self) -> Int64:
        return _lane_sum[Self.w](self)

    def count(self) -> Int:
        """Count selected inputs using the same unit weights as compaction ranks."""
        return Int(_lane_sum[Self.w](_Ranks(self.copy())))

    def _first[accepted: Bool](self) -> Int:
        # A partial pack is padded with failures. If all real inputs pass,
        # the first failing lane is exactly the end sentinel.
        for i in range(len(self)):
            var mask = _selected(self._values(i), self.upper)
            comptime if not accepted:
                mask = ~mask
            if mask.reduce_or():
                comptime for lane in range(Self.w):
                    if mask[lane]:
                        return i * Self.w + lane
        return len(self.items)

    def find(self) -> Optional[Int32]:
        var index = self._first[True]()
        if index == len(self.items):
            return None
        return Optional(self.items[index])

    def any(self) -> Bool:
        return self._first[True]() < len(self.items)

    def all(self) -> Bool:
        return self._first[False]() == len(self.items)

    def _require_space(self, size: Int) raises:
        if size < len(self.items):
            raise Error("masked output needs space for every input")

    def scan(self, mut output: List[Int64]) raises -> Int64:
        """Emit one inclusive prefix per input, carrying across pack boundaries."""
        self._require_space(len(output))
        var carry = Int64(0)
        for i in range(len(self)):
            var block = _prefix[1](self._read(i)) + carry
            carry = block[Self.w - 1]
            var first = i * Self.w
            if len(self.items) - first >= Self.w:
                # Checked once before traversal. Only complete packs reach here.
                output.unsafe_ptr().unsafe_store(first, block)
            else:
                for j in range(first, len(self.items)):
                    output[j] = block[j - first]
        return carry

    def compact(self, mut output: List[Int32]) raises -> Int:
        """Write selected inputs in order. Leave all later positions untouched."""
        self._require_space(len(output))
        var count = 0
        for i in range(len(self)):
            var x = self._values(i)
            var mask = _selected(x, self.upper)
            if mask.reduce_and():
                # A padded lane cannot pass. count <= i * w and this pack
                # is complete, so all lanes fit the validated output.
                output.unsafe_ptr().unsafe_store(count, x)
                count += Self.w
            elif mask.reduce_or():
                comptime for lane in range(Self.w):
                    if mask[lane]:
                        output[count] = x[lane]
                        count += 1
        return count


@fieldwise_init
struct _Ranks[w: SIMDLength, o: ImmOrigin](_IndexedView):
    """Project the same validated borrow to unit contributions for each match."""
    comptime Element = SIMD[DType.int64, Self.w]
    var source: _Masked[Self.w, Self.o]

    def __len__(self) -> Int:
        return len(self.source)

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        return _term[True](self.source._values(index), self.source.upper)


def _masked[w: SIMDLength, o: ImmOrigin](
    items: Span[Int32, o], upper: Int32
) raises -> _Masked[w, o]:
    return _Masked[w, o](items, upper)
