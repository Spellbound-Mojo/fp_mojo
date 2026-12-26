"""Native iterator sources and advancement, without callback application."""
from std.iter import Iterator, IterableOwned, iter
from std.builtin.rebind import rebind_var, downcast
from std.reflection import reflect
from std.sys.info import size_of


comptime _OwnedIterator[S: Movable & Deinitable] = downcast[S, IterableOwned].IteratorOwnedType
comptime _OwnedElement[S: Movable & Deinitable] = downcast[_OwnedIterator[S].Element, Movable & Deinitable]


def _array_source[S: Movable & Deinitable]() -> Bool:
    comptime if conforms_to(S, Iterator):
        return False
    else:
        # Array omits its length from IterableOwned. Nominal reflection only
        # selects the storage path. The protocol still supplies the element.
        return reflect[S].name().startswith("std.collections.array.Array[")


trait _Remaining:
    """Exact outputs left at this position, or None. Never pull or run user code."""
    def _remaining_count(self) -> Optional[Int]:
        ...


def _unit_range_cursor[I: AnyType]() -> Bool:
    return (I == type_of(iter(range(0)))) | (I == type_of(iter(range(0, 0))))


@inline(.always)
def _range_exhausted[I: Iterator](cursor: I) -> Bool:
    # The lower bound saturates for very wide ranges but is zero exactly
    # at exhaustion. An arbitrary iterator can report zero and still yield.
    comptime if _unit_range_cursor[I]():
        return cursor.bounds()[0] == 0
    else:
        return False


def _exact_native_cursor[I: Iterator]() -> Bool:
    comptime if conforms_to(I.Element, Movable & Deinitable):
        comptime T = downcast[I.Element, Movable & Deinitable]
        return _unit_range_cursor[I]() or I == _OwnedIterator[List[T]]
    else:
        return False


@inline(.always)
def _remaining_count[I: Iterator](source: I, done: Bool = False) -> Optional[Int]:
    if done:
        return Optional(0)
    comptime if conforms_to(I, _Remaining):
        return rebind[downcast[I, _Remaining]](source)._remaining_count()
    elif _exact_native_cursor[I]():
        # Only these native cursors have pure, exact upper bounds. A range
        # wider than Int.max saturates its lower bound and has no upper one.
        return source.bounds()[1]
    else:
        return None


def _selected_count[I: Iterator](source: I, done: Bool, selecting: Bool = True) -> Optional[Int]:
    # A predicate can discard any number of items. Once drop_while has
    # stopped testing, the complete remaining suffix passes through.
    var count = _remaining_count(source, done)
    if selecting and count != Optional(0):
        return None
    return count


def _shorter(left: Optional[Int], right: Optional[Int]) -> Optional[Int]:
    if left == Optional(0) or right == Optional(0):
        return Optional(0)
    if left and right:
        return Optional(min(left.value(), right.value()))
    return None


def _output_list[T: Movable & Deinitable, U: Movable & Deinitable, E: AnyType,
                 S: Movable & Deinitable](source: S, *, count: Optional[Int] = None) -> List[U]:
    # An indexed scan knows its validated count even without an input.
    # A raising step may stop at the first element of a large range.
    comptime if E == Never:
        var remaining = count
        if not remaining:
            comptime if S == List[T] or _array_source[S]():
                remaining = len(rebind[downcast[S, Sized]](source))
            elif conforms_to(S, Iterator):
                remaining = _remaining_count(rebind[downcast[S, Iterator]](source))
        # A representable element count can still overflow the byte size.
        if remaining and remaining.value() <= Int.max // max(1, size_of[U]()):
            return List[U](capacity=remaining.value())
    return List[U]()


def _buffer_owned[S: Movable & Deinitable](var source: S) -> List[_OwnedElement[S]]:
    # Keep the native iterator in this frame: Mojo 1.3's Array owning iterator
    # destroys transferred slots when moved. Draining it in place is safe.
    var result = _output_list[_OwnedElement[S], _OwnedElement[S], Never](source)
    for var item in rebind_var[downcast[S, IterableOwned]](source^):
        result.append(rebind_var[_OwnedElement[S]](item^))
    return result^


struct _CollectionSource[S: Movable & Deinitable](Iterator, _Remaining):
    comptime Element = _OwnedElement[Self.S]
    comptime Cursor: Iterator = (
        List[Self.Element].IteratorOwnedType if _array_source[Self.S]() else _OwnedIterator[Self.S]
    )
    var cursor: Self.Cursor

    def __init__(out self, var source: Self.S):
        comptime if _array_source[Self.S]():
            self.cursor = rebind_var[Self.Cursor](iter(_buffer_owned(source^)))
        else:
            self.cursor = rebind_var[Self.Cursor](iter(rebind_var[downcast[Self.S, IterableOwned]](source^)))

    def __next__(mut self) raises StopIteration -> Self.Element:
        return rebind_var[Self.Element](self.cursor.__next__())

    def _remaining_count(self) -> Optional[Int]:
        return _remaining_count(self.cursor)


# A source is a native iterator, used as it is, or an owned collection
# (IterableOwned: List, Dict, Set, ...), consumed into its own native iterator.
# An iterator is never passed through iter(): a value that is both would restart.
comptime _Source[S: Movable & Deinitable]: Iterator = (
    downcast[S, Iterator] if conforms_to(S, Iterator)
    else _CollectionSource[S]
)


def _source[S: Movable & Deinitable](var source: S) -> _Source[S]:
    """Take a source as its native iterator."""
    comptime if conforms_to(S, Iterator):
        return rebind_var[_Source[S]](source^)
    else:
        return rebind_var[_Source[S]](_CollectionSource[S](source^))


@inline(.always)
def _next_owned[T: Movable & Deinitable, I: Iterator](mut source: I) raises StopIteration -> T:
    # Recover the deinitializable element type before another pull can fail.
    # Iterator.Element alone does not promise implicit destruction.
    comptime assert I.Element == T
    if _range_exhausted(source):
        raise StopIteration()
    return rebind_var[T](source.__next__())


@inline(.always)
def _next_fused[I: Iterator](
    mut source: I, mut done: Bool
) raises StopIteration -> I.Element:
    """Remember exhaustion and never pull the source again after it ends."""
    if done:
        raise StopIteration()
    try:
        return source.__next__()
    except:
        done = True
        raise StopIteration()


def _next_optional[T: Movable & Deinitable, I: Iterator](mut source: I) -> Optional[T]:
    """Read once; an absent outer Optional means only source exhaustion."""
    try:
        # Public terminal signatures prove I.Element == T before refinement.
        return Optional(rebind_var[T](source.__next__()))
    except:
        return None


def _next_optional_fused[T: Movable & Deinitable, I: Iterator](
    mut source: I, mut done: Bool
) -> Optional[T]:
    """Read a live source once, remembering absence without polling again."""
    if done: return None
    var value = _next_optional[T](source)
    done = not value
    return value^
