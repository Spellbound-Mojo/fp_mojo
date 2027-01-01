"""Validate count and compact requests on borrowed positions."""

from ._selection import _SelectionRule
from ._selection_plan import _Membership
from ._sources import _IndexedView
from ._selection_views import _Selection, _membership
from ._count_dispatch import _count_known_or


trait _SelectionStrategy:
    """Execute a checked query over a borrowed selection, without owning progress."""
    comptime Source: _IndexedView
    comptime Rule: _SelectionRule
    comptime Membership: Int = 1

    @staticmethod
    def count(positions: _Selection[Self.Source, Self.Rule], plan: _Membership) -> Int:
        """Resolve a count whose membership proof still requires input reads."""
        ...

    @staticmethod
    def linear(positions: _Selection[Self.Source, Self.Rule]) -> Int: ...

    @staticmethod
    def compact[o: MutOrigin](
        positions: _Selection[Self.Source, Self.Rule], output: Span[Scalar[Self.Rule.Output], o]
    ) -> Int:
        ...

    @staticmethod
    @inline(.always)
    def _membership(positions: _Selection[Self.Source, Self.Rule]) -> _Membership:
        return _membership(positions.source, positions.operands)

    @staticmethod
    def _count(positions: _Selection[Self.Source, Self.Rule]) -> Int:
        return _count_known_or[_Selection[Self.Source, Self.Rule], Self.count](
            positions, Self._membership(positions)
        )

    @staticmethod
    def _compact[o: MutOrigin](
        positions: _Selection[Self.Source, Self.Rule], output: Span[Scalar[Self.Rule.Output], o],
    ) raises -> Int:
        if len(output) < len(positions):
            raise Error("masked output needs space for every input")
        if Self._membership(positions).rejects_all():
            return 0
        return Self.compact(positions, output)
