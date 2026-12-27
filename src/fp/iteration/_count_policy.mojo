"""Portable cost preference among already eligible count algorithms."""

from std.bit import count_leading_zeros
from ._count_plan import _CountChoices, _CountMethod


@inline(.always)
def _preferred_count_method(choices: _CountChoices, length: Int) -> _CountMethod:
    # Preserve the shared host/device policy: two edge searches and one
    # equality check must beat a full pass in the worst case. Eligibility
    # alone does not make an ordered search preferable on a tiny input.
    var depth = 64 - Int(count_leading_zeros(UInt64(length)))
    if choices.ordered and length > 2 * depth + 1:
        return .ordered
    if choices.unique:
        return .unique
    return .linear
