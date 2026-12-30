"""Adapt terminal requests and describe their native inputs and results."""

from std.sys.info import size_of
from std.builtin.rebind import downcast, rebind_var
from fp.callables.protocols import Unary
from fp.algebra._parallel import ParallelMonoid
from fp.iteration._evaluation import _Evaluation
from fp.iteration._views import _UnaryMap
from fp.iteration._selection import _Guarded, _guarded, _ValidGuard
from fp.iteration._selection_plan import _SelectionPlan, _SelectionOutput as Operation
from fp.iteration._view_facts import _facts
from fp.iteration._sources import _IndexedView
from fp.iteration._properties import _ScalarDType, _NativeScalar
from fp.iteration._placement import _Backend
from fp.iteration._pack_policy import _eligible, _prefer_packs
from fp.iteration._packs import _pack_width
from ._expression import ArrayBinding, Expression
from ._terminals import _Recurrence, _Result, Reduction, Prefix, Scan, _width, _require_slots
from .indexed import Indexed, indexed
from .terminals import _dense, _selection, _selection_width, _reduce, _require_reduction, run as _host_run
from ._stages import _Pass


def _write_host[B: ArrayBinding, dtype: DType, o: MutOrigin](
    host: Expression[B], target: Span[Scalar[dtype], o], backend: _Backend,
) raises:
    # Plan specialization hides the native view behind an associated
    # binding. Verify both equalities before restoring the span signature.
    comptime V = downcast[B._Source, _IndexedView]
    comptime assert B == Indexed[V] and V.Element == Scalar[dtype]
    _dense(rebind[Expression[Indexed[V]]](host), rebind[Span[V.Element, o]](target), backend)


@fieldwise_init
struct _Needs(Copyable):
    var packs: Bool
    var prefer: Bool
    var scratch: Int
    var hits: Optional[Int]
    var needs_input: Bool


def _needs[V: _IndexedView, //, dtype: DType, w: SIMDLength, result: DType = dtype](
    view: V,
) -> _Needs:
    return _Needs(_eligible[w](view), _prefer_packs[dtype, w, result](len(view)), 0, None, True)


@fieldwise_init
struct _Length(_Result, Defaultable):
    comptime Out = Int


trait _Action(_Result):

    def needs[V: _IndexedView](self, view: V) raises -> _Needs: ...

    def known(self, n: Int) raises -> Self.Out:
        raise Error("expected a selection proof")

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out: ...


# Only a borrowed destination has a span and carries a real origin.
comptime _OutputSpan[d: DType, into: Bool, o: MutOrigin] = (
    Span[Scalar[d], o] if into else type_of(None)
)


@fieldwise_init
struct _Write[dtype: DType, into: Bool = False, o: MutOrigin = MutUnsafeUntrackedOrigin](
    _Action, Defaultable where not into,
):
    comptime Out = type_of(None) if Self.into else List[Scalar[Self.dtype]]
    var output: _OutputSpan[Self.dtype, Self.into, Self.o]

    def __init__(out self) where not Self.into:
        self.output = None

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        comptime if Self.into:
            _require_slots(len(view), len(self.output))
        return _needs[Self.dtype, _pack_width[V, Self.dtype]()](view)

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        comptime if Self.into:
            _write_host(job, self.output, backend)
            return rebind_var[Self.Out](None)
        else:
            var out = List[Scalar[Self.dtype]](length=len(job), fill=0)
            _write_host(job, Span(out), backend)
            return out^


@fieldwise_init
struct _Fork[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool](_Action):
    comptime Policy = _Evaluation[2, Self.expensive]
    comptime D = _ScalarDType[Self.L.Arg]
    comptime A = _ScalarDType[Self.L.Out]
    comptime B = _ScalarDType[Self.R.Out]
    comptime Out = Tuple[List[Scalar[Self.A]], List[Scalar[Self.B]]]
    var left: Self.L
    var right: Self.R

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        comptime assert V.Element == Self.L.Arg == Self.R.Arg
        comptime assert _NativeScalar[V.Element] and _NativeScalar[Self.L.Out] and _NativeScalar[Self.R.Out]
        var spec = _Write[Self.D]().needs(view)
        comptime a = _pack_width[_UnaryMap[V, Self.L], Self.A]()
        comptime b = _pack_width[_UnaryMap[V, Self.R], Self.B]()
        spec.packs = spec.packs and min(a, b) > 1 and len(view) >= max(a, b)
        spec.scratch = Self.Policy(len(view)).required_space() * size_of[V.Element]()
        return spec^

    def _outputs[B: ArrayBinding & Copyable](self, binding: B, backend: _Backend) raises -> Self.Out:
        var a = Expression(binding.copy()).map(self.left.copy())
        var b = Expression(binding.copy()).map(self.right.copy())
        var first = List[Scalar[Self.A]](length=len(a), fill=0)
        var second = List[Scalar[Self.B]](length=len(b), fill=0)
        _write_host(a, Span(first), backend)
        _write_host(b, Span(second), backend)
        return (first^, second^)

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        comptime if Self.Policy.Store:
            var shared = _Write[Self.D]().host(job^, backend)
            return self._outputs(indexed(Span(shared)), backend)
        else:
            comptime assert conforms_to(V, Copyable)
            return self._outputs(job._binding, backend)


comptime _SelectionResult[compact: Bool, dtype: DType, into: Bool = False] = (
    List[Scalar[dtype]] if compact and not into else Int
)


# A count consumes membership alone. Use the same action as a bare filter,
# including for a queued submission. Guards already contain every projection
# needed to evaluate a later predicate.
comptime _Kept[P: Unary & Copyable, F: Unary & Copyable, compact: Bool] = _Select[
    P, F if compact else _Pass[P.Arg], compact,
]


@fieldwise_init
struct _Select[P: Unary & Copyable, F: Unary & Copyable, compact: Bool, into: Bool = False, dest: MutOrigin = MutUnsafeUntrackedOrigin](_Action):
    comptime Rule = _Guarded[Self.P, Self.F]
    comptime D = Self.Rule.Input
    comptime Y = Self.Rule.Output
    comptime Out = _SelectionResult[Self.compact, Self.Y, Self.into]
    var pred: Self.P
    var project: Self.F
    var output: _OutputSpan[Self.Y, Self.into, Self.dest]

    def to_span[o: MutOrigin](deinit self, output: Span[Scalar[Self.Y], o]) -> _Select[Self.P, Self.F, True, True, o]:
        comptime assert Self.compact and not Self.into
        return _Select[Self.P, Self.F, True, True, o](self.pred^, self.project^, output)

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        comptime if Self.into:
            comptime assert Self.compact
            _require_slots(len(view), len(self.output))
        comptime w = _selection_width[V, Self.Rule, Self.compact]()
        var n = len(view)
        var spec = _needs[Self.D, w, Self.Y if Self.compact else Self.D](view)
        comptime assert _ValidGuard[Self.P, Self.F]
        comptime Plan = _SelectionPlan[Operation.compact if Self.compact else Operation.count, Self.D, Self.Y]
        var proof = Plan(n, _guarded(self.pred.copy(), self.project.copy()), _facts(view))
        # A nonempty compact still needs the values at every matching
        # position. Only the selection plan can discharge that traversal.
        spec.hits = proof.known_count.copy()
        spec.needs_input = proof.needs_input
        return spec^

    def known(self, n: Int) raises -> Self.Out:
        comptime if Self.compact and not Self.into:
            debug_assert(n == 0)
            return rebind_var[Self.Out](List[Scalar[Self.Y]]())
        else:
            return rebind_var[Self.Out](n)

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        var q = job^.select(self.pred.copy(), self.project.copy())
        comptime if not Self.into:
            var values = List[Scalar[Self.Y]](length=len(q._positions) if Self.compact else 0, fill=0)
            var n = _selection[Self.compact](q, backend, Span(values))
            comptime if Self.compact:
                values.resize(n, 0)
                return rebind_var[Self.Out](values^)
            else:
                return rebind_var[Self.Out](n)
        else:
            return rebind_var[Self.Out](_selection[Self.compact](q, backend, self.output))


@fieldwise_init
struct _Reduce[P: ParallelMonoid](_Action):
    comptime Out = Self.P.Algebra.Value
    comptime D = _ScalarDType[Self.Out]
    var request: Reduction[Self.P]
    var allow_empty: Bool

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        if not self.allow_empty:
            _require_reduction(len(view))
        return _needs[Self.D, _pack_width[V, Self.D]()](view)

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        comptime assert V.Element == Self.Out
        return _reduce(job, self.request, backend)

def _rows(n: Int, rows: Int) raises -> _Needs:
    _ = _width(n, rows)
    return _Needs(False, False, 0, None, True)


@fieldwise_init
struct _Prefix[P: ParallelMonoid, reverse: Bool, exclusive: Bool](_Action):
    comptime D = _ScalarDType[Self.P.Algebra.Value]
    comptime Values = List[Scalar[Self.D]]
    comptime Out = Tuple[Self.Values, Self.Values]
    var request: Prefix[Self.P, Self.reverse, Self.exclusive]

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        return _rows(len(view), self.request.rows)

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        comptime assert V.Element == Self.P.Algebra.Value and V.Element == Scalar[Self.D]
        var finals = Self.Values(length=self.request.rows, fill=0)
        var output = Self.Values(length=len(job), fill=0)
        comptime assert conforms_to(V.Element, Copyable)
        _host_run(job, self.request, rebind[List[V.Element]](finals), rebind[List[V.Element]](output))
        return (finals^, output^)


@fieldwise_init
struct _Scan[
    C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
    step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
](_Action):
    comptime c = _ScalarDType[Self.C]
    comptime y = _ScalarDType[Self.Y]
    comptime Out = _Recurrence[Self.C, Self.X, Self.Y, Self.step, Self.reverse].Out
    var request: Scan[Self.C, Self.X, Self.Y, Self.step, Self.reverse]
    var seeds: Span[Self.C, Self.o]

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        comptime assert _NativeScalar[Self.C] and _NativeScalar[Self.Y]
        if len(self.seeds) != self.request.rows:
            raise Error("scan requires one seed per sequence")
        return _rows(len(view), self.request.rows)

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        comptime assert V.Element == Self.X and _NativeScalar[Self.C] and _NativeScalar[Self.Y]
        var finals = List[Scalar[Self.c]](length=self.request.rows, fill=0)
        var output = List[Scalar[Self.y]](length=len(job), fill=0)
        var starts = Expression(indexed(rebind[Span[Scalar[Self.c], Self.o]](self.seeds)))
        comptime assert Scalar[Self.c] == Self.C and V.Element == Self.X
        _host_run(job, self.request, starts, rebind[List[Self.C]](finals), rebind[List[Self.Y]](output))
        return rebind_var[Self.Out]((finals^, output^))
