"""Version-specific native collection storage helpers.

Adapted for Mojo 1.3.0.dev2026120405 (06742f62), modular/modular revision
530c7a57238acb8668f207d04e3278c95803d1d3 (Mojo/stdlib/std/collections).
Dict has separate state and capacity constructors. Deque has no public
configuration getters. StringDict.deinit_with moves entries
but cannot transfer its backing Dict intact. List.pop() emits a debug_assert
StringSlice check even under -O3, so hot traversal loops use _unsafe_pop and
_unsafe_drop when non-emptiness is guaranteed by construction. Keep all private
collection field accesses here until equivalent public operations preserve
ownership, order and cost.
"""
from std.collections import Array, Deque, StringDict, KeyElement
from std.collections.dict import DictEntry
from std.hash import DefaultHashBuilder, DefaultComptimeHasher, HasherBuilder
from std.memory import MaybeUninit
from std.traits.copyable import is_trivially_copyable
from std.traits.deinitable import is_trivially_deinitable


# Reading a slot by value leaves the Array intact. Only admit elements for
# which neither this copy nor the eventual destruction can be observed.
comptime _TrivialArrayElement[T: Movable & Deinitable] = (
    conforms_to(T, Copyable) and is_trivially_copyable[T] and is_trivially_deinitable[T]
)


@inline(.always)
def _read_array[T: Copyable & Deinitable, N: Int](items: Array[T, N], index: Int) -> T:
    comptime assert _TrivialArrayElement[T]
    return items[index].copy()


@always_inline
def _unsafe_pop[T: Movable & Deinitable](mut xs: List[T]) -> T:
    """Pop and move out the top element of a non-empty `List` without `debug_assert` overhead."""
    var n = len(xs) - 1
    var value = xs.unsafe_ptr().unsafe_offset(n).unsafe_take_pointee()
    xs._len = n
    return value^


@always_inline
def _unsafe_drop[T: Movable & Deinitable](mut xs: List[T]):
    """Pop and destroy the top element of a non-empty `List` without `debug_assert` overhead."""
    var n = len(xs) - 1
    xs.unsafe_ptr().unsafe_offset(n).unsafe_deinit_pointee()
    xs._len = n


def _empty_deque_like[T: Movable & Deinitable, U: Movable & Deinitable](
    source: Deque[T]
) -> Deque[U]:
    # The public constructor retains bounded eviction and shrink policy.
    return Deque[U](capacity=source._capacity, min_capacity=source._min_capacity,
                    maxlen=source._maxlen, shrink=source._shrink)


def _empty_dict_like[K: KeyElement & Deinitable, T: Movable & Deinitable,
                     U: Movable & Deinitable,
                     H: HasherBuilder & Copyable & Defaultable & Deinitable](
    source: Dict[K, T, H]
) -> Dict[K, U, H]:
    # Replace the default builder before inserting any keys into the reserved table.
    var result = Dict[K, U, H](capacity=len(source))
    result._hash_builder = source.hasher().copy()
    return result^


def _take_entry[K: KeyElement & Deinitable, T: Movable & Deinitable](
    var entry: DictEntry[K, T]
) -> Tuple[K, T]:
    # DictEntry.deinit_with transfers both fields in one synchronous call.
    # The callback initializes the pair exactly once before we take it.
    var pair = MaybeUninit[Tuple[K, T]]()
    def take(var key: K, var value: T) {ref pair}:
        pair.unsafe_write((key^, value^))
    entry^.deinit_with(take)
    return pair^.unsafe_assume_init()


def _take_string_dict[T: Movable & Deinitable](
    var source: StringDict[T]
) -> Dict[String, T, DefaultHashBuilder[DefaultComptimeHasher]]:
    # Reinitialize the moved field before destruction; no entry is copied.
    var native = source._dict^
    source._dict = Dict[String, T, DefaultHashBuilder[DefaultComptimeHasher]]()
    return native^


def _string_dict_from_native[T: Movable & Deinitable](
    var native: Dict[String, T, DefaultHashBuilder[DefaultComptimeHasher]]
) -> StringDict[T]:
    var result = StringDict[T]()
    result._dict = native^
    return result^
