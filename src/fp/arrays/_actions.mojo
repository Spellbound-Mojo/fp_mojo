"""Adapt terminal requests and describe their native inputs and results."""

from std.sys.info import size_of
from std.builtin.rebind import downcast, rebind_var
from fp.callables.protocols import Unary
from fp.algebra._parallel import ParallelMonoid
from fp.iteration._evaluation import _Evaluation
from fp.iteration._views import _UnaryMap
from fp.iteration._cpu_lanes import _each_pack
from fp.iteration._lanes import _ScalarLanes
from fp.iteration._selection import _Guarded
from fp.iteration._sources import _IndexedView
from fp.iteration.consumers import Fold
from fp.iteration._properties import _ScalarDType, _NativeScalar
from fp.iteration._placement import _Backend
from fp.iteration._pack_policy import _eligible, _prefer_packs
from fp.iteration._packs import _pack_width
from ._expression import ArrayBinding, Expression
from ._terminals import _Recurrence, _FoldRows, _RowSink, _Result, Reduction, Prefix, Scan, _width, _require_slots
from .indexed import Indexed, _borrow
from .terminals import _dense, _PreparedSelection, _reduce, _require_reduction, run as _host_run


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


trait _HostAction(_Result):
    comptime Prepared[V: _IndexedView]: Movable & Deinitable

    def prepare[V: _IndexedView](
        self, var job: Expression[Indexed[V]],
    ) raises -> Tuple[_Needs, Self.Prepared[V]]: ...

    def known(self, n: Int) raises -> Self.Out:
        raise Error("expected a selection proof")

    def host[V: _IndexedView](
        self, var job: Self.Prepared[V], backend: _Backend,
    ) raises -> Self.Out: ...


trait _Action(_HostAction):
    """Ordinary terminals only need the bound expression after validation."""
    comptime Prepared[V: _IndexedView]: Movable & Deinitable = Expression[Indexed[V]]

    def needs[V: _IndexedView](self, view: V) raises -> _Needs: ...

    def prepare[V: _IndexedView](
        self, var job: Expression[Indexed[V]],
    ) raises -> Tuple[_Needs, Self.Prepared[V]]:
        var spec = self.needs(job._binding._view)
        comptime assert Self.Prepared[V] == Expression[Indexed[V]]
        return (spec^, rebind_var[Self.Prepared[V]](job^))


@fieldwise_init
struct _Length(_Action, Defaultable):
    comptime Out = Int

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        return _Needs(False, False, 0, len(view), False)

    def known(self, n: Int) raises -> Int:
        return n

    def host[V: _IndexedView](self, var job: Expression[Indexed[V]], backend: _Backend) raises -> Int:
        return len(job)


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

    def _outputs[V: _IndexedView](self, view: V, backend: _Backend) -> Self.Out:
        var first = List[Scalar[Self.A]](length=len(view), fill=0)
        var second = List[Scalar[Self.B]](length=len(view), fill=0)
        var a = Span(first)
        var b = Span(second)
        var left = _ScalarLanes[Self.L, Self.D, Self.A, True](self.left.copy())
        var right = _ScalarLanes[Self.R, Self.D, Self.B, True](self.right.copy())

        # The two output dtypes can differ. Both writers consume the
        # same source pack and retain separate mutable span origins.
        def write[w: Int](i: Int, x: SIMD[Self.D, w]) {imm a, imm b, imm left, imm right}:
            a.unsafe_ptr().unsafe_store(i, left(x))
            b.unsafe_ptr().unsafe_store(i, right(x))

        if backend == .simd:
            _each_pack[_pack_width[V, Self.D](), Self.D](view, write)
        else:
            _each_pack[1, Self.D](view, write)
        return (first^, second^)

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        comptime if Self.Policy.Store:
            var shared = _Write[Self.D]().host(job^, backend)
            return self._outputs(_borrow(Span(shared))._view, backend)
        else:
            return self._outputs(job._binding._view, backend)


comptime _SelectionResult[compact: Bool, dtype: DType, into: Bool = False] = (
    List[Scalar[dtype]] if compact and not into else Int
)


@fieldwise_init
struct _Select[P: Unary & Copyable, F: Unary & Copyable, compact: Bool, into: Bool = False, dest: MutOrigin = MutUnsafeUntrackedOrigin](_HostAction):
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

    comptime Prepared[V: _IndexedView] = _PreparedSelection[V, Self.P, Self.F, Self.compact]

    def prepare[V: _IndexedView](
        self, var job: Expression[Indexed[V]],
    ) raises -> Tuple[_Needs, Self.Prepared[V]]:
        comptime if Self.into:
            comptime assert Self.compact
            _require_slots(len(job), len(self.output))
        comptime Plan = Self.Prepared[V]
        comptime w = Plan.Width
        var spec = _needs[Self.D, w, Self.Y if Self.compact else Self.D](job._binding._view)
        var q = job^.select(self.pred.copy(), self.project.copy())
        comptime if Self.compact:
            var plan = Plan.Query._plan_for[.compact](q._positions)
            spec.hits = plan.known_count.copy()
            spec.needs_input = plan.needs_input
            return (spec^, Plan(q^, rebind_var[Plan.Proof](None)))
        else:
            # An unresolved rank can still use order or uniqueness. Keep
            # its proof with the exact selection that established it.
            var proof = Plan.Query._membership(q._positions)
            spec.hits = proof.count()
            spec.needs_input = not spec.hits
            return (spec^, Plan(q^, rebind_var[Plan.Proof](proof^)))

    def known(self, n: Int) raises -> Self.Out:
        comptime if Self.compact and not Self.into:
            debug_assert(n == 0)
            return rebind_var[Self.Out](List[Scalar[Self.Y]]())
        else:
            return rebind_var[Self.Out](n)

    def host[V: _IndexedView](
        self, var job: Self.Prepared[V], backend: _Backend,
    ) raises -> Self.Out:
        comptime if not Self.into:
            var values = List[Scalar[Self.Y]](length=len(job.selection._positions) if Self.compact else 0, fill=0)
            var n = job.run(backend, Span(values))
            comptime if Self.compact:
                values.resize(n, 0)
                return rebind_var[Self.Out](values^)
            else:
                return rebind_var[Self.Out](n)
        else:
            return rebind_var[Self.Out](job.run(backend, self.output))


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
struct _FoldEach[C: Fold, make: def() thin -> C](_Action, _RowSink):
    comptime Out = List[Self.C.Out]
    var rows: Int

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        return _rows(len(view), self.rows)

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        var result = Self.Out(capacity=self.rows)
        var width = len(job) // self.rows
        for row in range(self.rows):
            result.append(_FoldRows[Self.C, Self.make]._at(job._binding._view, row, width))
        return result^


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
        var starts = Expression(_borrow(rebind[Span[Scalar[Self.c], Self.o]](self.seeds)))
        comptime assert Scalar[Self.c] == Self.C and V.Element == Self.X
        _host_run(job, self.request, starts, rebind[List[Self.C]](finals), rebind[List[Self.Y]](output))
        return rebind_var[Self.Out]((finals^, output^))
