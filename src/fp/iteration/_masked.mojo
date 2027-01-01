"""Scalar and contiguous CPU traversal of positional selections."""

from ._queries import _SelectionStrategy
from ._selection_count import _selection_count
from ._selection_plan import _Membership
from ._selection import _SelectionRule
from ._cpu_lanes import _each_pack
from ._rank import _count_matches
from ._sources import _IndexedView
from ._selection_views import _Selection


struct _Batches[w: SIMDLength, V: _IndexedView, R: _SelectionRule](_SelectionStrategy):
    """Traverse scalar or contiguous inputs using one statically bound load."""
    comptime Source = Self.V
    comptime Rule = Self.R
    comptime Positions = _Selection[Self.V, Self.R]
    comptime Membership = Self.w

    @staticmethod
    @inline(.always)
    def count(positions: Self.Positions, plan: _Membership) -> Int:
        return _selection_count[Self](positions, plan)

    @staticmethod
    def linear(positions: Self.Positions) -> Int:
        return _count_matches[Self.w](positions.source, positions.operands)

    @staticmethod
    def compact[o: MutOrigin](positions: Self.Positions, output: Span[Scalar[Self.R.Output], o]) -> Int:
        var count = 0
        ref rule = positions.operands

        def write[w: Int](i: Int, values: SIMD[Self.R.Input, w]) {imm rule, imm output, mut count}:
            var mask = rule.matches(values)
            if not mask.reduce_or():
                return
            var x = rule.projected(values, mask)
            if mask.reduce_and():
                # At most i previous matches. The complete pack fits
                # the checked capacity, including the scalar remainder.
                output.unsafe_ptr().unsafe_store(count, x)
                count += w
            else:
                comptime for lane in range(w):
                    if mask[lane]:
                        output[count] = x[lane]
                        count += 1

        _each_pack[Self.w, Self.R.Input](positions.source, write)
        return count
