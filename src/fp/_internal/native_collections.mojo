"""Version-specific native collection storage helpers, without callbacks.

Qualified against Mojo 1.2.0 (2016d0cd), modular/modular revision
527d069ee11a41ac5320af1f9402db0a66b2b868 (Mojo/stdlib/std/collections).
Deque has no public configuration getters. StringDict.deinit_with moves entries
but cannot transfer its backing Dict intact. List.pop() emits a debug_assert
StringSlice check even under -O3, so hot traversal loops use _unsafe_pop and
_unsafe_drop when non-emptiness is guaranteed by construction. Keep all private
collection field accesses here until equivalent public operations preserve
ownership, order and cost.
"""
from std.collections import Deque, StringDict
from std.hash import default_comp_time_hasher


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


def _take_string_dict[T: Movable & Deinitable](
    var source: StringDict[T]
) -> Dict[String, T, default_comp_time_hasher]:
    # Reinitialize the moved field before destruction; no entry is copied.
    var native = source._dict^
    source._dict = Dict[String, T, default_comp_time_hasher]()
    return native^


def _string_dict_from_native[T: Movable & Deinitable](
    var native: Dict[String, T, default_comp_time_hasher]
) -> StringDict[T]:
    var result = StringDict[T]()
    result._dict = native^
    return result^
