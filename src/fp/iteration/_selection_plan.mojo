"""Selection decisions derived from the current rule and input guarantees."""

from ._properties import _FactInteger, _IntFacts, _IntTest, _as_int
from ._lanes import _MembershipTest


@fieldwise_init
struct _Membership(Copyable):
    """Facts about input values and the test on those same values."""
    var length: Int
    var facts: _IntFacts
    var test: Optional[_IntTest]

    @staticmethod
    @inline(.always)
    def for_rule[R: _MembershipTest](n: Int, rule: R, var facts: _IntFacts) -> Self:
        if n == 0:
            return Self(n, facts^, None)
        # Even an unprofiled or mutable buffer has the element type's bounds.
        # Stronger facts must come from the same view as the current query.
        comptime Item = Scalar[R.Input]
        comptime if _FactInteger[Item]:
            facts.lower = max(facts.lower, _as_int(Item.min))
            facts.upper = min(facts.upper, _as_int(Item.max))
            var test = rule._test(facts)
            return Self(n, facts^, test^)
        else:
            # A lane comparison can execute without a lossless Int proof.
            return Self(n, _IntFacts.unknown(), None)

    @inline(.always)
    def count(self) -> Optional[Int]:
        """Exact count from a uniform decision or a fully populated integer interval."""
        if self.length == 0:
            return Optional(0)
        if self.test:
            var uniform = self.test.value().uniform(self.facts)
            if uniform:
                return Optional(self.length if uniform.value() else 0)
            # Distinct integers filling the enclosing interval cover every
            # value exactly once, even if their order was lost. Check the
            # span without subtracting two potentially distant endpoints.
            var first = self.facts.lower
            var span = self.length - 1
            if self.facts.unique and first <= Int.max - span and first + span == self.facts.upper:
                ref test = self.test.value()
                var lo = max(first, test.lower)
                var hi = min(self.facts.upper, test.upper)
                var hits = hi - lo + 1 if lo <= hi else 0
                return Optional(self.length - hits if test.negated else hits)
        return None

    @inline(.always)
    def rejects_all(self) -> Bool:
        var known = self.count()
        return known and known.value() == 0
