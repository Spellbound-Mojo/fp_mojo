"""Conservative order, uniqueness and lossless integer bounds for indexed views."""

from std.builtin.rebind import downcast, rebind_var
from std.sys.info import size_of


comptime _SelectionInteger[T: AnyType] = (
    T == Int8 or T == UInt8 or T == Int16 or T == UInt16 or T == Int32 or T == UInt32
)

# Bounds use native Int. Only accept element types whose entire range fits.
comptime _FactInteger[T: AnyType] = T == Int or _SelectionInteger[T]


@inline(.always)
def _as_int[T: Movable & Deinitable](var x: T) -> Int:
    # size_of is available at specialization, after Mojo checks where clauses.
    comptime assert _FactInteger[T]
    comptime assert T == Int or size_of[Int]() >= 8
    return Int(rebind_var[downcast[T, Intable]](x^))


enum _Order:
    case unknown
    case ascending
    case descending


@fieldwise_init
struct _IntFacts(Copyable):
    """Order allows equal neighbors. Bounds enclose every value and may be loose."""
    var order: _Order
    var unique: Bool
    var lower: Int
    var upper: Int

    @staticmethod
    def unknown() -> Self:
        return Self(.unknown, False, Int.min, Int.max)

    @staticmethod
    def endpoints(first: Int, last: Int, unique: Bool) -> Self:
        # Only for a source known to be monotone.
        if first > last:
            return Self(.descending, unique, last, first)
        return Self(.ascending, unique, first, last)

    def clamped(self, low: Int, high: Int) -> Self:
        # A floor or cap is monotone. Only an unchanged interval proves
        # that previously distinct values cannot collide.
        var unchanged = low <= self.lower and self.upper <= high
        return Self(
            self.order, self.unique and unchanged,
            min(high, max(low, self.lower)), min(high, max(low, self.upper)),
        )

    def reindexed(self, positions: Self, size: Int) -> Self:
        # A subsequence cannot widen the domain. Its indices must also
        # be distinct before we can transfer uniqueness.
        var order = _Order.unknown
        if self.order != .unknown and positions.order != .unknown:
            order = _Order.ascending if self.order == positions.order else _Order.descending
        var lower = self.lower
        var upper = self.upper
        if self.unique and self.order != .unknown and size > 0:
            # A strictly ordered integer sequence advances at least one
            # unit per position. Skipped ends tighten even loose bounds.
            # The full sequence fits in the old interval, so neither
            # adjustment can overflow. Never subtract the value endpoints.
            var first = max(0, positions.lower)
            var last = min(size - 1, positions.upper)
            if first <= last:
                var trailing = size - 1 - last
                lower += first if self.order == .ascending else trailing
                upper -= trailing if self.order == .ascending else first
        return Self(order, self.unique and positions.unique, lower, upper)


@fieldwise_init
struct _IntTest(Copyable):
    """Exact membership in a closed integer interval or its complement.

    Keep strict comparisons as complements. Neither endpoint needs to
    move by one, even when the key is Int.min or Int.max.
    """
    var lower: Int
    var upper: Int
    var negated: Bool

    @staticmethod
    def equal(key: Int, negated: Bool = False) -> Self:
        return Self(key, key, negated)

    @staticmethod
    def constant(accepted: Bool) -> Self:
        return Self(Int.min, Int.max, not accepted)

    def uniform(self, source: _IntFacts) -> Optional[Bool]:
        if source.upper < self.lower or source.lower > self.upper:
            return Optional(self.negated)
        if self.lower <= source.lower and source.upper <= self.upper:
            return Optional(not self.negated)
        return None

    def before_clamp(self, low: Int, high: Int) -> Self:
        """Which inputs pass this test after clamping to [low, high]?"""
        if self.upper < low or self.lower > high:
            return Self.constant(self.negated)
        # Every input beyond a matching endpoint maps onto that endpoint.
        return Self(
            Int.min if self.lower <= low else self.lower,
            Int.max if self.upper >= high else self.upper,
            self.negated,
        )


trait _HasIntFacts:
    """Provide conservative facts without reading elements or invoking callbacks.

    The facts must hold for the lifetime of the current view. In particular,
    a mutable alias cannot be the basis of a cached observation.
    """
    def _int_facts(self) -> _IntFacts:
        ...


def _stride_facts(start: Int, count: Int, step: Int) -> _IntFacts:
    if count == 0:
        return _IntFacts.unknown()
    # Decline the proof if either intermediate could wrap. Avoid abs(Int.min).
    if count > 2:
        var limit = Int.max // (count - 1)
        if step > limit or step < -limit:
            return _IntFacts.unknown()
    var delta = (count - 1) * step
    if (delta > 0 and start > Int.max - delta) or (delta < 0 and start < Int.min - delta):
        return _IntFacts.unknown()
    return _IntFacts.endpoints(start, start + delta, count == 1 or step != 0)


def _inspect_ints[dtype: DType](items: Span[Scalar[dtype], _]) -> _IntFacts:
    comptime assert _FactInteger[Scalar[dtype]]
    if not items:
        return _IntFacts.unknown()
    var previous = _as_int(items[0])
    var lower = previous
    var upper = previous
    var rising = True
    var falling = True
    var distinct = True
    for i in range(1, len(items)):
        var x = _as_int(items[i])
        rising &= previous <= x
        falling &= previous >= x
        distinct &= previous != x
        lower = min(lower, x)
        upper = max(upper, x)
        previous = x
    # Nonadjacent duplicates can only be ruled out this way in sorted data.
    if rising or falling:
        return _IntFacts.endpoints(_as_int(items[0]), previous, distinct)
    return _IntFacts(.unknown, False, lower, upper)
