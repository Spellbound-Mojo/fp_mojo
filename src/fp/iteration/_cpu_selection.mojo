"""Choose a host traversal only after a typed query needs input values."""

from std.sys import simd_width_of
from ._placement import _Backend
from ._pack_policy import _use_packs
from ._masked import _Batches
from ._packs import _pack_width
from ._selection_count import _selection_count
from ._queries import _SelectionStrategy
from ._selection import _SelectionRule
from ._selection_plan import _Membership
from ._sources import _IndexedView
from ._selection_views import _Selection


struct _CPU[V: _IndexedView, R: _SelectionRule, route: _Backend = .unavailable](_SelectionStrategy):
    """Choose separately for each consumer of the same borrowed positions."""
    comptime Source = Self.V
    comptime Rule = Self.R
    comptime Positions = _Selection[Self.V, Self.R]
    comptime One = _Batches[1, Self.V, Self.R]

    comptime Membership = _pack_width[Self.V, Self.R.Input]()
    # Compaction already checks every mixed mask before projecting.
    comptime Compact = min(Self.Membership, simd_width_of[Self.R.Output]())

    @staticmethod
    @inline(.always)
    def count(positions: Self.Positions, plan: _Membership) -> Int:
        return _selection_count[Self](positions, plan)

    @staticmethod
    @inline(.always)
    def linear(positions: Self.Positions) -> Int:
        comptime w = Self.Membership
        if Self.route == .simd or (Self.route == .unavailable and _use_packs[Self.R.Input, w](positions.source)):
            return _Batches[w, Self.V, Self.R].linear(positions)
        return Self.One.linear(positions)

    @staticmethod
    @inline(.always)
    def compact[o: MutOrigin](positions: Self.Positions, output: Span[Scalar[Self.R.Output], o]) -> Int:
        if Self.route == .simd or (Self.route == .unavailable and _use_packs[Self.R.Input, Self.Compact, Self.R.Output](positions.source)):
            return _Batches[Self.Compact, Self.V, Self.R].compact(positions, output)
        return Self.One.compact(positions, output)
