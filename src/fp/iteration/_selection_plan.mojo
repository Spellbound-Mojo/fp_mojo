"""Selection decisions derived from the current rule and input guarantees."""

from ._properties import _IntFacts, _IntTest, _as_int
from ._selection import _SelectionRule, _check_selection_type


enum _SelectionOutput:
    """Result requested by a consumer that visits the entire selection."""
    case compact
    case total
    case scan


def _check_length[dtype: DType](n: Int64) raises:
    _check_selection_type[dtype]()
    # Each projection stays in the source type. At the two limits,
    # 2**32 * Int32.min and 2**31 * UInt32.max both fit in Int64.
    comptime limit = Int64(1) << 31 if dtype == .uint32 else Int64(1) << 32
    if n > limit:
        raise Error("too many inputs for exact masked addition")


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
        comptime Item = Scalar[R.dtype]
        facts.lower = max(facts.lower, _as_int(Item.min))
        facts.upper = min(facts.upper, _as_int(Item.max))
        var test = rule._test(facts)
        return Self(n, facts^, test^)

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


struct _SelectionPlan[op: _SelectionOutput, dtype: DType](Copyable):
    """Decide the required reads and writes before choosing a traversal.

    When no input is needed the scalar result is zero. Only a positional
    scan must still write a prefix of zeroes. Compaction writes nothing.
    """
    comptime Rank = Self.op == .compact
    comptime HasVector = Self.op != .total
    comptime WritesPrefixes = Self.op == .scan
    comptime Written = Self.dtype if Self.Rank else DType.int64
    var length: Int
    var needs_input: Bool

    @inline(.always)
    def __init__[R: _SelectionRule](out self, n: Int, rule: R, var facts: _IntFacts) raises:
        comptime assert R.dtype == Self.dtype
        # Check arithmetic even if the predicate rejects the entire domain.
        comptime if Self.Rank:
            _check_selection_type[Self.dtype]()
        else:
            _check_length[Self.dtype](Int64(n))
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
