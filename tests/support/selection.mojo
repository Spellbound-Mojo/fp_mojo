"""Own experimental queries and request explicit widths in tests and benchmarks."""

from std.builtin.rebind import rebind_var
from fp.iteration._cpu_selection import _CPU
from fp.iteration._masked import _Batches
from fp.iteration._packs import _MaxPackWidth
from fp.iteration._queries import _SelectionStrategy
from fp.iteration._selection import _SelectionRule
from fp.algebra.monoids import _ExactSum
from fp.arrays import Expression, Indexed, Prefix, run
from fp.iteration import find_map, any as any_of, all as all_of
from fp.iteration._packs import _load, _can_pack
from fp.iteration._pack_policy import _use_packs
from fp.iteration._sources import _PackView
from fp.iteration._view_terminals import _indexed_combine
from .exact_addition import _ExactAddition
from fp.iteration._selection_views import _Selection
from fp.iteration._sources import _IndexedView, _SpanView


@fieldwise_init
struct _Widened[S: _SelectionStrategy, o: ImmOrigin](_PackView):
    """The experiment sums in Int64 even when the projection is narrow."""
    comptime Element = Int64
    var positions: Pointer[_Selection[Self.S.Source, Self.S.Rule], Self.o]

    def __len__(self) -> Int:
        return len(self.positions[])

    def _can_pack(self) -> Bool:
        return _can_pack(self.positions[].source)

    def _read(self, i: Int) -> Int64:
        var item = self.positions[]._read(i)
        return Int64(item.value()) if item else 0

    def _read_pack[w: SIMDLength, dtype: DType](self, i: Int) -> SIMD[dtype, w]:
        comptime assert dtype == DType.int64
        ref rule = self.positions[].operands
        var values = _load[w, Self.S.Source, Self.S.Rule.Input](self.positions[].source, i)
        return rule.projected(values, rule.matches(values)).cast[dtype]()


@fieldwise_init
struct _Query[S: _SelectionStrategy](Movable):
    """Keep the original owner and borrow it once per query."""
    comptime Item = Scalar[Self.S.Rule.Output]
    comptime Positions = _Selection[Self.S.Source, Self.S.Rule]
    var positions: Self.Positions

    def _into_positions(deinit self) -> Self.Positions:
        return self.positions^

    def weights(self) -> _Widened[Self.S, origin_of(self)]:
        return _Widened[Self.S, origin_of(self)](Pointer(to=self.positions))

    def _empty(self) raises -> Bool:
        _ExactAddition[Self.S.Rule.Output].check_length(Int64(len(self.positions)))
        return Self.S._membership(self.positions).rejects_all()

    def total(self) raises -> Int64:
        if self._empty():
            return 0
        var terms = self.weights()
        comptime Sum = _ExactSum[.int64].Algebra
        comptime w = Self.S.Membership
        comptime if w > 1:
            comptime automatic = Self.S == _CPU[Self.S.Source, Self.S.Rule]
            if not automatic or _use_packs[Self.S.Rule.Input, w, .int64](self.positions.source):
                return _indexed_combine[Sum, type_of(terms), w](terms)
        return _indexed_combine[Sum](terms)

    def count(self) -> Int:
        return Self.S._count(self.positions)

    def find(self) -> Optional[Self.Item]:
        if Self.S._membership(self.positions).rejects_all():
            return None

        def selected(var i: Int) {imm self} -> Optional[Self.Item]:
            return self.positions._read(i)

        return find_map(range(len(self.positions)), selected)

    def _truth[some: Bool](self) -> Bool:
        var known = Self.S._membership(self.positions).count()
        if known:
            return known.value() != 0 if some else known.value() == len(self.positions)

        def matches(i: Int) {imm self} -> Bool:
            var x = _load[1, Self.S.Source, Self.S.Rule.Input](self.positions.source, i)
            return Bool(self.positions.operands.matches(x))

        comptime if some:
            return any_of(range(len(self.positions)), matches)
        else:
            return all_of(range(len(self.positions)), matches)

    def any(self) -> Bool:
        return self._truth[True]()

    def all(self) -> Bool:
        return self._truth[False]()

    def scan(self, mut output: List[Int64]) raises -> Int64:
        if self._empty():
            if len(output) < len(self.positions):
                raise Error("masked output needs space for every input")
            for i in range(len(self.positions)):
                output[i] = 0
            return 0
        var totals: List[Int64] = [0]
        var expression = Expression(Indexed(self.weights()))
        run(expression, Prefix[_ExactSum[.int64]](1), totals, output)
        return totals[0]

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
