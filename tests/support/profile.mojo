"""Owned inspected storage and the observations valid for that owner."""

from fp.iteration._sources import _ContiguousView, _load_span
from fp.iteration._properties import _FactInteger, _HasIntFacts, _IntFacts, _as_int


def _inspect_ints[dtype: DType](items: Span[Scalar[dtype], _]) -> _IntFacts:
    comptime assert _FactInteger[Scalar[dtype]], "integer profile requires lossless native Int bounds"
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


struct _IntegerProfile[dtype: DType](_ContiguousView, _HasIntFacts):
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
