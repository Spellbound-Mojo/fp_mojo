"""Selection decisions derived from the current rule and input guarantees."""

from ._exact_addition import _ExactAddition
from ._properties import _FactInteger, _IntFacts, _IntTest, _as_int
from ._selection import _SelectionRule


enum _SelectionOutput:
    """Result requested by a consumer that visits the entire selection."""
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
        """Exact count when the whole input domain has one answer."""
        if self.length == 0:
            return Optional(0)
        if self.test:
            var uniform = self.test.value().uniform(self.facts)
            if uniform:
                return Optional(self.length if uniform.value() else 0)
        return None

    @inline(.always)
    def rejects_all(self) -> Bool:
        var known = self.count()
        return known and known.value() == 0


struct _SelectionPlan[
    op: _SelectionOutput, dtype: DType, output: DType = dtype,
](Copyable):
    """Decide the required reads and writes before choosing a traversal.

    When no input is needed the scalar result is zero. Only a positional
    scan must still write a prefix of zeroes. Compaction writes nothing.
    """
    comptime Rank = Self.op == .compact
    comptime HasVector = Self.op != .total
    comptime WritesPrefixes = Self.op == .scan
    comptime Accumulator = _ExactAddition[Self.output].Accumulator
    comptime Written = Self.output if Self.Rank else Self.Accumulator
    var length: Int
    var needs_input: Bool

    @inline(.always)
    def __init__[R: _SelectionRule](out self, n: Int, rule: R, var facts: _IntFacts) raises:
        comptime assert R.Input == Self.dtype and R.Output == Self.output
        # Check arithmetic even if the predicate rejects the entire domain.
        comptime if not Self.Rank:
            _ExactAddition[Self.output].check_length(Int64(n))
        self.length = n
        self.needs_input = not _Membership.for_rule(n, rule, facts^).rejects_all()

    def required_space(self) -> Int:
        """The vector capacity contract holds even for a known empty result."""
        return self.length if Self.HasVector else 0

    def require_space(self, available: Int) raises:
        if available < self.required_space():
            raise Error("masked output needs space for every input")

    def zero_prefix(self) -> Int:
        """How many vector entries to clear when returning a known zero."""
        return self.length if Self.WritesPrefixes and not self.needs_input else 0
