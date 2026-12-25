"""Selection results and preconditions independent of how inputs are visited."""

from ._selection import _SelectionRule, _check_selection_type
from ._sources import _IndexedView
from ._views import _Selection, _facts
from ._properties import _HasIntFacts


def _check_length[dtype: DType](n: Int64) raises:
    _check_selection_type[dtype]()
    # Each projection stays in the source type. At the two limits,
    # 2**32 * Int32.min and 2**31 * UInt32.max both fit in Int64.
    comptime limit = Int64(1) << 31 if dtype == .uint32 else Int64(1) << 32
    if n > limit:
        raise Error("too many inputs for exact masked addition")


@inline(.always)
def _contribution[rank: Bool, R: _SelectionRule, w: SIMDLength](
    rule: R, x: SIMD[R.dtype, w], mask: SIMD[DType.bool, w]
) -> SIMD[DType.int64, w]:
    # A selected zero counts as one. Counting never invokes the projection.
    comptime if rank:
        return mask.cast[DType.int64]()
    else:
        return rule.projected(x, mask).cast[DType.int64]()


trait _SelectionStrategy:
    """Execute a checked query over a borrowed selection, without owning progress."""
    # Spell out the selection type at this boundary. Mojo 1.3 crashes
    # resolving find() through a default associated alias on the trait.
    comptime Source: _IndexedView
    comptime Rule: _SelectionRule

    @staticmethod
    def first[accepted: Bool](
        positions: _Selection[Self.Source, Self.Rule]
    ) -> Optional[Scalar[Self.Rule.dtype]]:
        """Return the original input at the first decisive position."""
        ...

    @staticmethod
    def reduce[rank: Bool](positions: _Selection[Self.Source, Self.Rule]) -> Int64:
        """Sum unit or projected contributions after validation."""
        ...

    @staticmethod
    def scan(positions: _Selection[Self.Source, Self.Rule], mut output: List[Int64]) -> Int64:
        ...

    @staticmethod
    def compact(
        positions: _Selection[Self.Source, Self.Rule], mut output: List[Scalar[Self.Rule.dtype]]
    ) -> Int:
        ...


@fieldwise_init
struct _Query[S: _SelectionStrategy](Movable):
    """Keep the original owner and borrow it once per query."""
    comptime Item = Scalar[Self.S.Rule.dtype]
    comptime Positions = _Selection[Self.S.Source, Self.S.Rule]
    var positions: Self.Positions

    def _into_positions(deinit self) -> Self.Positions:
        return self.positions^

    def total(self) raises -> Int64:
        _check_length[Self.S.Rule.dtype](Int64(len(self.positions)))
        var known = self._known_count()
        if known and known.value() == 0:
            return 0
        return Self.S.reduce[False](self.positions)

    @inline(.always)
    def _known_count(self) -> Optional[Int]:
        # Span reads carry no cached evidence. Omit this path entirely
        # when the source cannot supply any facts.
        comptime if conforms_to(Self.S.Source, _HasIntFacts):
            var proof = _facts(self.positions.source)
            var uniform = self.positions.operands._uniform(proof)
            if uniform:
                return Optional(len(self.positions) if uniform.value() else 0)
        return None

    def count(self) -> Int:
        var known = self._known_count()
        if known:
            return known.value()
        # Every unit-weight partial sum is bounded by the input length.
        return Int(Self.S.reduce[True](self.positions))

    def find(self) -> Optional[Self.Item]:
        var known = self._known_count()
        if known and known.value() == 0:
            return None
        var first = Self.S.first[True](self.positions)
        if not first:
            return None
        return Optional(self.positions.operands.project(first.unsafe_take()))

    def any(self) -> Bool:
        var known = self._known_count()
        if known:
            return known.value() != 0
        return Bool(Self.S.first[True](self.positions))

    def all(self) -> Bool:
        var known = self._known_count()
        if known:
            return known.value() == len(self.positions)
        return not Self.S.first[False](self.positions)

    def _require_space(self, size: Int) raises:
        if size < len(self.positions):
            raise Error("masked output needs space for every input")

    def scan(self, mut output: List[Int64]) raises -> Int64:
        """Emit one inclusive prefix per input, including rejected positions."""
        _check_length[Self.S.Rule.dtype](Int64(len(self.positions)))
        self._require_space(len(output))
        var known = self._known_count()
        if known and known.value() == 0:
            for i in range(len(self.positions)):
                output[i] = 0
            return 0
        return Self.S.scan(self.positions, output)

    def compact(self, mut output: List[Self.Item]) raises -> Int:
        """Write matches in order and leave all later positions untouched."""
        self._require_space(len(output))
        var known = self._known_count()
        if known and known.value() == 0:
            return 0
        return Self.S.compact(self.positions, output)
