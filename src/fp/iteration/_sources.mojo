"""Independent domains and the cursors that consume them."""

from std.builtin.rebind import downcast, rebind_var
from std.iter import IterableOwned, Iterator, iter
from std.collections import Array
from fp._internal.native_collections import _TrivialArrayElement, _read_array
from ._advance import _OwnedIterator, _Remaining


@inline(.always)
def _in_domain(index: Int, length: Int) -> Bool:
    return 0 <= index and index < length


trait _IndexedView(Sized, Movable, Deinitable):
    """A stable finite domain with independent, repeatable reads.

    Each valid position produces a fresh owned value. Implementations retain
    the storage and origins they read. A read may neither mutate the source
    nor rely on evaluation order. Device compilation is a separate property.
    """
    comptime Element: Movable & Deinitable

    def _read(self, index: Int) -> Self.Element:
        """Read a position already checked against this view's domain."""
        ...

    @inline(.always)
    def __getitem__(self, index: Int) -> Self.Element:
        debug_assert(_in_domain(index, len(self)))
        return self._read(index)

    def at(self, index: Int) -> Optional[Self.Element]:
        if not _in_domain(index, len(self)):
            return None
        return Optional(self._read(index))

    def _cursor(var self) -> _Cursor[Self]:
        # A view may supply its own consuming iterator to retain extra
        # capabilities. It must visit exactly the indexed values in order.
        comptime if conforms_to(Self, IterableOwned):
            comptime assert _OwnedIterator[Self].Element == Self.Element
            return iter(rebind_var[downcast[Self, IterableOwned]](self^))
        else:
            return _IndexedCursor[Self](self^)


comptime _Cursor[V: _IndexedView]: Iterator = (
    _OwnedIterator[V] if conforms_to(V, IterableOwned) else _IndexedCursor[V]
)


struct _IndexedCursor[V: _IndexedView](Iterator, _Remaining):
    """Consume a fixed-domain view without borrowing a field across moves."""
    comptime Element = Self.V.Element
    var owner: Self.V
    var position: Int

    def __init__(out self, var owner: Self.V):
        self.owner = owner^
        self.position = 0

    def _into_owner(deinit self) -> Self.V:
        return self.owner^

    def _remaining_count(self) -> Optional[Int]:
        return Optional(len(self.owner) - self.position)

    @inline(.always)
    def __next__(mut self) raises StopIteration -> Self.Element:
        if self.position == len(self.owner):
            raise StopIteration()
        var index = self.position
        self.position += 1
        return self.owner._read(index)


def _check_slice(length: Int, start: Int, stop: Int, step: Int) raises:
    # Strict half-open bounds. Every valid index * step is below stop - start.
    if start < 0 or stop < start or stop > length or step <= 0:
        raise Error("invalid indexed slice")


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


trait _PackView(_IndexedView):
    """Read full packs when the current layout permits native loading."""

    def _can_pack(self) -> Bool:
        ...

    def _read_pack[w: SIMDLength, dtype: DType](self, first: Int) -> SIMD[dtype, w]:
        ...


trait _ContiguousView(_PackView):
    """Read a complete pack of scalar elements in increasing index order.

    The pack must agree with independent reads and require no staging.
    A span keeps its original origin and a list borrows its owner. Return
    values so neither borrow needs to escape through a common span type.
    """
    @inline(.always)
    def _can_pack(self) -> Bool:
        return True


@inline(.always)
def _load_span[w: SIMDLength, dtype: DType, T: Copyable & Deinitable, o: ImmOrigin](
    items: Span[T, o], first: Int
) -> SIMD[dtype, w]:
    # Only a complete pack may load from the live span, with scalar alignment.
    comptime assert T == Scalar[dtype]
    debug_assert(0 <= first <= len(items) - w)
    return rebind[Span[Scalar[dtype], o]](items).unsafe_ptr().unsafe_load[width=w](first)


@fieldwise_init
struct _SpanView[T: Copyable & Deinitable, o: ImmOrigin](
    _ContiguousView, IterableOwned, Copyable
) where _TrivialArrayElement[T]:
    """Borrow stable List, Array or Span storage through its native span.

    The caller keeps storage and values stable. Copies and destruction
    must be trivial, including when a cursor skips an entire prefix.
    """
    comptime Element = Self.T
    comptime IteratorOwnedType = _SpanCursor[Self.T, Self.o]
    var items: Span[Self.T, Self.o]

    def __len__(self) -> Int:
        return len(self.items)

    @inline(.always)
    def _read_pack[w: SIMDLength, dtype: DType](self, first: Int) -> SIMD[dtype, w]:
        return _load_span[w, dtype](self.items, first)

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        return self.items[index].copy()

    def __iter__(var self) -> Self.IteratorOwnedType:
        return Self.IteratorOwnedType(self^)


@fieldwise_init
struct _SpanCursor[T: Copyable & Deinitable, o: ImmOrigin](
    _ContiguousCursor
) where _TrivialArrayElement[T]:
    """Advance the view itself, with no second position or storage owner."""
    comptime Element = Self.T
    comptime Suffix = Span[Self.T, Self.o]
    var _view: _SpanView[Self.T, Self.o]

    def __init__(out self, items: Self.Suffix):
        self._view = _SpanView(items)

    def _into_view(deinit self) -> _SpanView[Self.T, Self.o]:
        return self._view^

    @inline(.always)
    def _suffix(self) -> Self.Suffix:
        return self._view.items

    @inline(.always)
    def _keep_unchecked(mut self, start: Int, stop: Int):
        self._view.items = self._view.items[start:stop]

    @inline(.always)
    def __next__(mut self) raises StopIteration -> Self.Element:
        if not len(self._view):
            raise StopIteration()
        var item = self._view._read(0)
        _ = self._advance(1)
        return item^


@fieldwise_init
struct _ArrayView[T: Copyable & Deinitable, N: Int](_IndexedView):
    """Keep the inline owner opt-in until its stack and move costs are bounded."""
    comptime Element = Self.T
    var items: Array[Self.T, Self.N]

    def __len__(self) -> Int:
        return Self.N

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        return _read_array(self.items, index)


def _array_cursor[T: Copyable & Deinitable, N: Int](var items: Array[T, N]) -> (
    _IndexedCursor[_ArrayView[T, N]]
) where _TrivialArrayElement[T]:
    return _ArrayView(items^)._cursor()
