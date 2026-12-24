"""Conservative facts for independently readable native Int values."""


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

    def reindexed(self, positions: Self) -> Self:
        # A subsequence cannot widen the domain. Its indices must also
        # be distinct before we can transfer uniqueness.
        var order = _Order.unknown
        if self.order != .unknown and positions.order != .unknown:
            order = _Order.ascending if self.order == positions.order else _Order.descending
        return Self(order, self.unique and positions.unique, self.lower, self.upper)


trait _HasIntFacts:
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


def _inspect_ints(items: Span[Int, _]) -> _IntFacts:
    if not items:
        return _IntFacts.unknown()
    var previous = items[0]
    var lower = previous
    var upper = previous
    var rising = True
    var falling = True
    var distinct = True
    for i in range(1, len(items)):
        var x = items[i]
        rising &= previous <= x
        falling &= previous >= x
        distinct &= previous != x
        lower = min(lower, x)
        upper = max(upper, x)
        previous = x
    # Nonadjacent duplicates can only be ruled out this way in sorted data.
    if rising or falling:
        return _IntFacts.endpoints(items[0], previous, distinct)
    return _IntFacts(.unknown, False, lower, upper)
