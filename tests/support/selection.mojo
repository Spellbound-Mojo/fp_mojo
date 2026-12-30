"""Own experimental queries and request explicit widths in tests and benchmarks."""

from std.builtin.rebind import rebind_var
from fp.iteration._cpu_selection import _CPU
from fp.iteration._masked import _Batches
from fp.iteration._packs import _MaxPackWidth
from fp.iteration._queries import _SelectionStrategy
from fp.iteration._selection import _SelectionRule
from fp.iteration._selection_plan import _SelectionOutput, _SelectionPlan
from fp.iteration._selection_views import _Selection
from fp.iteration._sources import _IndexedView, _SpanView


@fieldwise_init
struct _Query[S: _SelectionStrategy](Movable):
    """Keep the original owner and borrow it once per query."""
    comptime Item = Scalar[Self.S.Rule.Output]
    comptime Positions = _Selection[Self.S.Source, Self.S.Rule]
    var positions: Self.Positions

    def _into_positions(deinit self) -> Self.Positions:
        return self.positions^

    @inline(.always)
    def _plan[op: _SelectionOutput](self) raises -> _SelectionPlan[op, Self.S.Rule.Input, Self.S.Rule.Output]:
        return Self.S._plan_for[op](self.positions)

    def total(self) raises -> Int64:
        var plan = self._plan[.total]()
        if not plan.needs_input:
            return 0
        return Self.S.reduce[False](self.positions)

    def count(self) -> Int:
        return Self.S._count(self.positions)

    def find(self) -> Optional[Self.Item]:
        if Self.S._membership(self.positions).rejects_all():
            return None
        var first = Self.S.first[True](self.positions)
        if not first:
            return None
        return Optional(self.positions.operands.project(first.unsafe_take()))

    def any(self) -> Bool:
        var known = Self.S._membership(self.positions).count()
        if known:
            return known.value() != 0
        return Bool(Self.S.first[True](self.positions))

    def all(self) -> Bool:
        var known = Self.S._membership(self.positions).count()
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
        return Self.S._compact(self.positions, Span(output))

def _cpu[V: _IndexedView, T: Movable & Deinitable, R: _SelectionRule](
    var positions: _Selection[V, R, T]
) -> _Query[_CPU[V, R]] where V.Element == Scalar[R.Input] and T == Scalar[R.Output]:
    """Keep one owner. Logical proofs and output checks precede dispatch."""
    # Infer the native payload independently before checking its equality.
    # Mojo 1.3 cannot infer R through the Optional's associated output dtype.
    comptime Query = _Query[_CPU[V, R]]
    return Query(rebind_var[Query.Positions](positions^))


comptime _Scalar[V: _IndexedView, R: _SelectionRule] = (
    _Query[_Batches[1, V, R]]
)


def _scalar[V: _IndexedView, T: Movable & Deinitable, R: _SelectionRule](
    var positions: _Selection[V, R, T]
) -> _Scalar[V, R] where V.Element == Scalar[R.Input] and T == Scalar[R.Output]:
    """Read one input at a time from any compatible indexed producer."""
    comptime Query = _Scalar[V, R]
    return Query(rebind_var[Query.Positions](positions^))


comptime _Packed[w: SIMDLength, o: ImmOrigin, R: _SelectionRule] = (
    _Query[_Batches[w, _SpanView[Scalar[R.Input], o], R]]
)


def _packed[
    w: SIMDLength, dtype: DType, o: ImmOrigin, T: Movable & Deinitable, R: _SelectionRule,
](
    var positions: _Selection[_SpanView[Scalar[dtype], o], R, T]
) -> _Packed[w, o, R] where dtype == R.Input and T == Scalar[R.Output]:
    """Only span-backed selections have the storage required for a wide load."""
    # Infer native input/output types independently, as in _cpu. Restating
    # their checked equalities preserves origins without numeric conversion.
    comptime assert 1 <= w <= _MaxPackWidth, "masked width must be in 1 through 16"
    comptime Packs = _Packed[w, o, R]
    return Packs(rebind_var[Packs.S.Positions](positions^))
