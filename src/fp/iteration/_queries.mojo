"""Adapt indexed selections to synchronous queries and borrowed host outputs."""

from ._selection import _SelectionRule
from ._selection_plan import _Membership, _SelectionOutput, _SelectionPlan
from ._sources import _IndexedView
from ._selection_views import _Selection
from ._view_facts import _facts
from ._count_dispatch import _count_known_or


trait _SelectionStrategy:
    """Execute a checked query over a borrowed selection, without owning progress."""
    # Spell out the selection type at this boundary. Mojo 1.3 crashes
    # resolving find() through a default associated alias on the trait.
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


@inline(.always)
def _count_using[S: _SelectionStrategy](
    positions: _Selection[S.Source, S.Rule], plan: _Membership,
) -> Int:
    return S.count(positions, plan)


@fieldwise_init
struct _Query[S: _SelectionStrategy](Movable):
    """Keep the original owner and borrow it once per query."""
    comptime Item = Scalar[Self.S.Rule.Output]
    comptime Positions = _Selection[Self.S.Source, Self.S.Rule]
    var positions: Self.Positions

    def _into_positions(deinit self) -> Self.Positions:
        return self.positions^

    @staticmethod
    @inline(.always)
    def _membership(positions: Self.Positions) -> _Membership:
        return _Membership.for_rule(
            len(positions), positions.operands, _facts(positions.source)
        )

    @staticmethod
    @inline(.always)
    def _plan_for[op: _SelectionOutput](positions: Self.Positions) raises -> _SelectionPlan[op, Self.S.Rule.Input, Self.S.Rule.Output]:
        return _SelectionPlan[op, Self.S.Rule.Input, Self.S.Rule.Output](
            len(positions), positions.operands, _facts(positions.source)
        )

    @inline(.always)
    def _plan[op: _SelectionOutput](self) raises -> _SelectionPlan[op, Self.S.Rule.Input, Self.S.Rule.Output]:
        return Self._plan_for[op](self.positions)

    def total(self) raises -> Int64:
        var plan = self._plan[.total]()
        if not plan.needs_input:
            return 0
        return Self.S.reduce[False](self.positions)

    def count(self) -> Int:
        return Self._count(self.positions)

    @staticmethod
    def _count(positions: Self.Positions) -> Int:
        return _count_known_or[Self.Positions, _count_using[Self.S]](
            positions, Self._membership(positions)
        )

    def find(self) -> Optional[Self.Item]:
        if Self._membership(self.positions).rejects_all():
            return None
        var first = Self.S.first[True](self.positions)
        if not first:
            return None
        return Optional(self.positions.operands.project(first.unsafe_take()))

    def any(self) -> Bool:
        var known = Self._membership(self.positions).count()
        if known:
            return known.value() != 0
        return Bool(Self.S.first[True](self.positions))

    def all(self) -> Bool:
        var known = Self._membership(self.positions).count()
        if known:
            return known.value() == len(self.positions)
        return not Self.S.first[False](self.positions)

    def scan(self, mut output: List[Int64]) raises -> Int64:
        """Emit one inclusive prefix per input, including rejected positions."""
        var plan = self._plan[.scan]()
        plan.require_space(len(output))
        if not plan.needs_input:
            for i in range(plan.zero_prefix()):
                output[i] = 0
            return 0
        return Self.S.scan(self.positions, output)

    def compact(self, mut output: List[Self.Item]) raises -> Int:
        """Write matches in order and leave all later positions untouched."""
        return Self._compact(self.positions, Span(output))

    @staticmethod
    def _compact[o: MutOrigin](positions: Self.Positions, output: Span[Self.Item, o]) raises -> Int:
        var plan = Self._plan_for[.compact](positions)
        plan.require_space(len(output))
        if not plan.needs_input:
            return 0
        return Self.S.compact(positions, output)
