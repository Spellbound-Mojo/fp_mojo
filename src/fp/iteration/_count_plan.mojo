"""Count eligibility without reading source values."""

from ._selection_plan import _Membership


enum _CountMethod:
    case linear
    case ordered
    case unique


struct _CountChoices(Copyable):
    """Separate valid indexed algorithms from the policy that prefers one."""
    var ordered: Bool
    var unique: Bool

    @inline(.always)
    def __init__(out self, plan: _Membership, integer_source: Bool):
        self.ordered = False
        self.unique = False
        if integer_source and plan.test:
            ref test = plan.test.value()
            self.ordered = plan.facts.order != .unknown
            self.unique = plan.facts.unique and test.lower == test.upper

    def allows(self, method: _CountMethod) -> Bool:
        match method:
            case .linear: return True
            case .ordered: return self.ordered
            case .unique: return self.unique
