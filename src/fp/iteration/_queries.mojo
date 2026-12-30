"""Validate count and compact requests on borrowed positions."""

from ._selection import _SelectionRule
from ._selection_plan import _Membership, _SelectionOutput, _SelectionPlan
from ._sources import _IndexedView
from ._selection_views import _Selection
from ._view_facts import _facts
from ._count_dispatch import _count_known_or


trait _SelectionStrategy:
    """Execute a checked query over a borrowed selection, without owning progress."""
    # Spell out the selection type at this boundary. Mojo 1.3 crashes
    # resolving the experimental find() through a default associated alias.
    comptime Source: _IndexedView
    comptime Rule: _SelectionRule

    @staticmethod
    def count(positions: _Selection[Self.Source, Self.Rule], plan: _Membership) -> Int:
        """Resolve a count whose membership proof still requires input reads."""
        ...

    @staticmethod
    def first[accepted: Bool](
        positions: _Selection[Self.Source, Self.Rule]
    ) -> Optional[Scalar[Self.Rule.Input]]:
        """Return the original input at the first decisive position."""
        ...

    @staticmethod
    def reduce[rank: Bool](positions: _Selection[Self.Source, Self.Rule]) -> Int64:
        """Sum unit or projected contributions after validation."""
        ...

    @staticmethod
    def scan(positions: _Selection[Self.Source, Self.Rule], mut output: List[Int64]) -> Int64:
        ...

    @staticmethod
    def compact[o: MutOrigin](
        positions: _Selection[Self.Source, Self.Rule], output: Span[Scalar[Self.Rule.Output], o]
    ) -> Int:
        ...

    @staticmethod
    @inline(.always)
    def _membership(positions: _Selection[Self.Source, Self.Rule]) -> _Membership:
        return _Membership.for_rule(
            len(positions), positions.operands, _facts(positions.source)
        )

    @staticmethod
    @inline(.always)
    def _plan_for[op: _SelectionOutput](
        positions: _Selection[Self.Source, Self.Rule],
    ) raises -> _SelectionPlan[op, Self.Rule.Input, Self.Rule.Output]:
        return _SelectionPlan[op, Self.Rule.Input, Self.Rule.Output](
            len(positions), positions.operands, _facts(positions.source)
        )

    @staticmethod
    def _count(positions: _Selection[Self.Source, Self.Rule]) -> Int:
        return _count_known_or[_Selection[Self.Source, Self.Rule], Self.count](
            positions, Self._membership(positions)
        )

    @staticmethod
    def _compact[o: MutOrigin](
        positions: _Selection[Self.Source, Self.Rule], output: Span[Scalar[Self.Rule.Output], o],
    ) raises -> Int:
        var plan = Self._plan_for[.compact](positions)
        plan.require_space(len(output))
        if not plan.needs_input:
            return 0
        return Self.compact(positions, output)
