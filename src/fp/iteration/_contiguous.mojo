"""A contiguous suffix is an additional capability of the current cursor."""

from std.iter import Iterator
from std.builtin.rebind import rebind_var
from std.os import abort
from std.sys.info import size_of
from fp._internal.native_collections import _TrivialArrayElement
from fp.algebra.monoids import IntSumMonoid
from ._advance import _Remaining
from ._masked import _Masked, _masked
from ._terminal import _Resumable, _resume_next
from ._views import _check_slice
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

    def _keep_unchecked(mut self, start: Int, stop: Int):
        """Retain a validated half-open interval of the unread suffix."""
        ...

    @inline(.always)
    def _advance(mut self, count: Int) -> Bool:
        """Consume a valid prefix or return False without changing position."""
        var n = len(self._suffix())
        if count < 0 or count > n:
            return False
        self._keep_unchecked(count, n)
        return True

    def _prefix_length(self, count: Int) -> Int:
        # Native take/drop clamp counts. Explicit advances and slices are strict.
        return min(max(count, 0), len(self._suffix()))

    def _take(var self, count: Int) -> Self:
        var stop = self._prefix_length(count)
        self._keep_unchecked(0, stop)
        return self^

    def _drop(var self, count: Int) -> Self:
        _ = self._advance(self._prefix_length(count))
        return self^

    def _slice(var self, start: Int, stop: Int) raises -> Self:
        _check_slice(len(self._suffix()), start, stop, 1)
        self._keep_unchecked(start, stop)
        return self^

    def _remaining_count(self) -> Optional[Int]:
        return Optional(len(self._suffix()))


@fieldwise_init
struct _SpanCursor[T: Copyable & Deinitable, o: ImmOrigin](
    _ContiguousCursor
) where _TrivialArrayElement[T]:
    """Borrow a List, Array or Span through its native read-only Span conversion.

    The owner must keep values and storage stable. The same rule as the
    indexed Array reader makes copies and skipped destruction unobservable.
    """
    comptime Element = Self.T
    comptime Suffix = Span[Self.T, Self.o]
    var _items: Self.Suffix

    @inline(.always)
    def _suffix(self) -> Self.Suffix:
        return self._items

    @inline(.always)
    def _keep_unchecked(mut self, start: Int, stop: Int):
        self._items = self._items[start:stop]

    @inline(.always)
    def __next__(mut self) raises StopIteration -> Self.Element:
        var tail = self._suffix()
        if not tail:
            raise StopIteration()
        var item = tail[0].copy()
        _ = self._advance(1)
        return item^


def _below[w: SIMDLength, o: ImmOrigin](
    var source: _SpanCursor[Int32, o], upper: Int32
) raises -> _Masked[w, o]:
    """Consume the cursor and retain its unread borrow for a pure comparison."""
    return _masked[w](source._suffix(), upper)


@inline(.always)
def _equal_prefix[w: SIMDLength, o: ImmOrigin](items: Span[Int, o], key: Int) -> Int:
    # Read only complete packs.
    # Widen native Int values explicitly without recasting their storage.
    if not items or items[0] != key:
        return 0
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


@fieldwise_init
struct _RunChunks[
    I: _ContiguousCursor,
    read: def(I.Suffix, Int) thin -> Int,
    width: SIMDLength,
    adaptive: Bool,
](Iterator, _Remaining, _Resumable):
    """Feed weighted inputs into the same reduction as run_lengths."""
    comptime Element = Tuple[Int, Int]
    comptime _Output = Self.Element
    # After a miss, leave four packs to scalar traversal. An odd stride
    # avoids repeatedly checking the same offset in power-of-two runs.
    comptime _interval = 4 * Self.width + 1 if Self.adaptive else 1
    var source: Self.I
    var until_probe: Int
    var key: Int

    def _remaining_count(self) -> Optional[Int]:
        var n = len(self.source._suffix())
        return Optional(n) if n <= 1 else None

    @inline(.always)
    def __next__(mut self) raises StopIteration -> Self.Element:
        return _resume_next[Self.Element](self)

    @inline(.always)
    def _drive[E: AnyType, Emit: def(var Self.Element) raises E -> Bool, resume: Bool](
        mut self, mut emit: Emit
    ) raises E -> Bool:
        comptime assert Self.I.Element == Int
        # The reducer can stop or raise on the first item of a new run.
        # Save progress before emitting. Only continuations may be batched.
        var step = self.until_probe
        var key = self.key
        while True:
            for offset in range(step):
                try:
                    key = rebind_var[Int](self.source.__next__())
                except:
                    return True
                self.key = key
                self.until_probe = step - offset - 1
                if not emit((key, 1)):
                    return False
            var count = Self.read(self.source._suffix(), key)
            # A long continuation warrants checking again just after
            # the first key of the next run.
            step = 1 if count >= Self.width else Self._interval
            if count:
                if not self.source._advance(count):
                    abort("invalid contiguous prefix")
                self.until_probe = step
                if not emit((key, count)):
                    return False


# Bind the prefix reader where the span's original element origin is known.
comptime _SpanChunks[w: SIMDLength, o: ImmOrigin, adaptive: Bool] = _RunChunks[
    _SpanCursor[Int, o], _equal_prefix[w, o], w, adaptive
]


def _contiguous_runs[w: SIMDLength, o: ImmOrigin, adaptive: Bool = False](
    var source: _SpanCursor[Int, o]
) -> _Runs[Int, IntSumMonoid, _SpanChunks[w, o, adaptive]]:
    # Pull one key before the first probe. Its value replaces the initial zero.
    return _reduce_runs[Int, IntSumMonoid](_SpanChunks[w, o, adaptive](source^, 1, 0))
