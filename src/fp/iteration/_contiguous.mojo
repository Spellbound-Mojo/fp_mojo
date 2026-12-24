"""A contiguous suffix is an additional capability of the current cursor."""

from std.iter import Iterator
from std.os import abort
from std.sys.info import size_of
from fp.algebra.monoids import IntSumMonoid
from ._advance import _Remaining
from .runs import _Runs, _reduce_runs


trait _ContiguousCursor(Iterator, _Remaining):
    """Borrow all unread elements in pull order without evaluating user code.

    The suffix covers every unread item in stable, contiguous storage.
    It keeps the original borrow. Inspect it only before advancing.
    Advancing by n is equivalent to taking and discarding those n items.
    """
    comptime Suffix: Sized & Copyable & Deinitable

    def _suffix(self) -> Self.Suffix:
        ...

    def _advance(mut self, count: Int) -> Bool:
        """Consume a valid prefix or return False without changing position."""
        ...

    def _remaining_count(self) -> Optional[Int]:
        return Optional(len(self._suffix()))


@fieldwise_init
struct _SpanCursor[o: ImmOrigin](_ContiguousCursor):
    """Borrow native integers. The caller must keep storage stable during traversal."""
    comptime Element = Int
    comptime Suffix = Span[Int, Self.o]
    var _items: Self.Suffix

    @inline(.always)
    def _suffix(self) -> Self.Suffix:
        return self._items

    @inline(.always)
    def _advance(mut self, count: Int) -> Bool:
        if count < 0 or count > len(self._items):
            return False
        self._items = self._items[count:]
        return True

    @inline(.always)
    def __next__(mut self) raises StopIteration -> Int:
        var tail = self._suffix()
        if not tail:
            raise StopIteration()
        var item = tail[0]
        _ = self._advance(1)
        return item


@inline(.always)
def _equal_prefix[w: SIMDLength](items: Span[Int, _], key: Int) -> Int:
    # The caller has matched position zero. Read only complete packs.
    # Widen native Int values explicitly without recasting their storage.
    var i = 1
    comptime if w > 1:
        comptime assert size_of[Int]() <= size_of[Int64]()
        while i <= len(items) - w:
            var pack = SIMD[DType.int64, w]()
            comptime for lane in range(w):
                pack[lane] = Int64(items[i + lane])
            if not pack.eq(Int64(key)).reduce_and():
                break
            i += w
    while i < len(items) and items[i] == key:
        i += 1
    return i


@inline(.always)
def _chunk[w: SIMDLength, o: ImmOrigin](
    tail: Span[Int, o], previous: Optional[Int]
) raises StopIteration -> Tuple[Int, Int]:
    if not tail:
        raise StopIteration()
    var key = tail[0]
    # The reducer looks one entry ahead. Batch only continuations so
    # stopping at a boundary consumes just the next run's first key.
    if previous and previous.value() == key:
        return (key, _equal_prefix[w](tail, key))
    return (key, 1)


@fieldwise_init
struct _RunChunks[
    I: _ContiguousCursor,
    read: def(I.Suffix, Optional[Int]) raises StopIteration thin -> Tuple[Int, Int],
](Iterator, _Remaining):
    """Feed weighted inputs into the same reduction as run_lengths."""
    comptime Element = Tuple[Int, Int]
    var source: Self.I
    var previous: Optional[Int]

    def _remaining_count(self) -> Optional[Int]:
        var n = len(self.source._suffix())
        return Optional(n) if n <= 1 else None

    @inline(.always)
    def __next__(mut self) raises StopIteration -> Self.Element:
        comptime assert Self.I.Element == Int
        var (key, count) = Self.read(self.source._suffix(), self.previous)
        self.previous = Optional(key)
        if not self.source._advance(count):
            abort("invalid contiguous prefix")
        return (key, count)


# Bind the reader where the span origin is concrete. Returning a Span
# tied to the cursor instead would lose the original element origin.
comptime _SpanChunks[w: SIMDLength, o: ImmOrigin] = _RunChunks[_SpanCursor[o], _chunk[w, o]]


def _contiguous_runs[w: SIMDLength, o: ImmOrigin](
    var source: _SpanCursor[o]
) -> _Runs[Int, IntSumMonoid, _SpanChunks[w, o]]:
    return _reduce_runs[Int, IntSumMonoid](_SpanChunks[w, o](source^, None))
