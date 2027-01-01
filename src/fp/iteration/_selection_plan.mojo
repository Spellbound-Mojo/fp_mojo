"""Selection decisions derived from the current rule and input guarantees."""

from ._exact_addition import _ExactAddition
from ._properties import _FactInteger, _IntFacts, _IntTest, _as_int
from ._sources import _IndexedView
from ._view_facts import _facts
from ._selection import _SelectionRule


enum _SelectionOutput:
    """Result requested by a consumer that visits the entire selection."""
    case count
    case compact
    case total
    case scan


@fieldwise_init
struct _Membership(Copyable):
    """Facts about input values and the test on those same values."""
    var length: Int
    var facts: _IntFacts
    var test: Optional[_IntTest]

    @staticmethod
    def for_view[V: _IndexedView, R: _SelectionRule](view: V, rule: R) -> Self:
        comptime assert V.Element == Scalar[R.Input]
        return Self.for_rule(len(view), rule, _facts(view))

    @staticmethod
    @inline(.always)
    def for_rule[R: _SelectionRule](n: Int, rule: R, var facts: _IntFacts) -> Self:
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


struct _SelectionPlan[
    op: _SelectionOutput, dtype: DType, output: DType = dtype,
](Copyable):
    """Decide the required reads and writes before choosing a traversal.

    An exact count can answer a rank request. Other consumers still
    need values unless the selection is empty. A positional scan then
    writes one zero per position while compaction writes nothing.
    """
    comptime Rank = (Self.op == .compact) | (Self.op == .count)
    comptime HasVector = (Self.op == .compact) | (Self.op == .scan)
    comptime WritesPrefixes = Self.op == .scan
    comptime Accumulator = _ExactAddition[Self.output].Accumulator
    comptime Written = Self.output if Self.Rank else Self.Accumulator
    var length: Int
    var known_count: Optional[Int]
    var needs_input: Bool

    @inline(.always)
    def __init__[R: _SelectionRule](out self, n: Int, rule: R, var facts: _IntFacts) raises:
        comptime assert R.Input == Self.dtype and R.Output == Self.output
        # Check arithmetic even if the predicate rejects the entire domain.
        comptime if not Self.Rank:
            _ExactAddition[Self.output].check_length(Int64(n))
        self.length = n
        self.known_count = _Membership.for_rule(n, rule, facts^).count()
        self.needs_input = not self.known_count or (
            Self.op != .count and self.known_count.value() != 0
        )

    @staticmethod
    def vector_slots(n: Int) -> Int:
        return n if Self.HasVector else 0

    def required_space(self) -> Int:
        """The vector capacity contract holds even for a known empty result."""
        return Self.vector_slots(self.length)

    def require_space(self, available: Int) raises:
        if available < self.required_space():
            raise Error("masked output needs space for every input")

    def zero_prefix(self) -> Int:
        """How many vector entries to clear when returning a known zero."""
        return self.length if Self.WritesPrefixes and not self.needs_input else 0
