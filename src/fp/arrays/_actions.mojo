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
from fp.iteration._pack_policy import _prefer_packs
from fp.iteration._packs import _pack_width, _can_pack
from ._expression import ArrayBinding, Expression
from ._plan import _Node, _Query, _Forked
from ._terminals import _Recurrence, _Result, Count, Compact, Dense, Reduction, Prefix, Scan, _width
from .indexed import Indexed, indexed
from .terminals import _dense, _selection, _selection_width, _reduce, _require_reduction, _require_slots, run as _host_run
from ._math import _unary_symbol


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
    var fits: Bool
    var upload: Int
    var download: Int
    var scratch: Int
    var hits: Optional[Int]
    var needs_input: Bool
    var width: Int


def _needs[V: _IndexedView, //, dtype: DType, w: SIMDLength, result: DType = dtype](
    view: V, download: Int,
) -> _Needs:
    var n = len(view)
    return _Needs(w > 1 and n >= w and _can_pack(view), _prefer_packs[dtype, w, result](n),
                  True, 0, download, 0, None, True, n)


trait _Targets:
    """Map a terminal to a native adapter without importing its implementation."""
    comptime Write[d: DType]: AnyType
    comptime Into[d: DType, o: MutOrigin]: AnyType
    comptime Fork[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool]: AnyType
    comptime Select[P: Unary & Copyable, F: Unary & Copyable, compact: Bool]: AnyType
    comptime Reduce[P: ParallelMonoid]: AnyType
    comptime Prefix[P: ParallelMonoid, reverse: Bool, exclusive: Bool]: AnyType
    comptime Scan[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
    ]: AnyType


@fieldwise_init
struct _Length(_Result, Defaultable):
    comptime Out = Int


trait _Action(_Result):
    comptime Symbols: String = ""
    comptime Adapter[G: _Targets]: AnyType

    def needs[V: _IndexedView](self, view: V) raises -> _Needs: ...

    def known(self, n: Int) raises -> Self.Out:
        raise Error("expected a selection proof")

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out: ...


@fieldwise_init
struct _Write[dtype: DType](_Action, Defaultable):
    comptime Adapter[G: _Targets] = G.Write[Self.dtype]
    comptime Out = List[Scalar[Self.dtype]]

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        return _needs[Self.dtype, _pack_width[V, Self.dtype]()](view, len(view) * size_of[Scalar[Self.dtype]]())

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        var out = Self.Out(length=len(job), fill=0)
        _write_host(job, Span(out), backend)
        return out^


@fieldwise_init
struct _Into[dtype: DType, o: MutOrigin](_Action):
    comptime Adapter[G: _Targets] = G.Into[Self.dtype, Self.o]
    comptime Out = type_of(None)
    var output: Span[Scalar[Self.dtype], Self.o]

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        _require_slots(len(view), len(self.output))
        return _Write[Self.dtype]().needs(view)

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        _write_host(job, self.output, backend)
        return None


@fieldwise_init
struct _Fork[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool](_Action):
    comptime Adapter[G: _Targets] = G.Fork[Self.L, Self.R, Self.expensive]
    comptime Symbols = _unary_symbol[Self.L]() + _unary_symbol[Self.R]()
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
        spec.download = len(view) * (size_of[Self.L.Out]() + size_of[Self.R.Out]())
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


comptime _SelectionResult[compact: Bool, dtype: DType] = List[Scalar[dtype]] if compact else Int


@fieldwise_init
struct _Select[P: Unary & Copyable, F: Unary & Copyable, compact: Bool](_Action):
    comptime Adapter[G: _Targets] = G.Select[Self.P, Self.F, Self.compact]
    comptime Symbols = _unary_symbol[Self.P]() + _unary_symbol[Self.F]()
    comptime Rule = _Guarded[Self.P, Self.F]
    comptime D = Self.Rule.Input
    comptime Y = Self.Rule.Output
    comptime Out = _SelectionResult[Self.compact, Self.Y]
    var pred: Self.P
    var project: Self.F

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        comptime w = _selection_width[V, Self.Rule, Self.compact]()
        var n = len(view)
        var bytes = size_of[Int64]() + (n * size_of[Scalar[Self.Y]]() if Self.compact else 0)
        var spec = _needs[Self.D, w, Self.Y if Self.compact else Self.D](view, bytes)
        comptime assert _ValidGuard[Self.P, Self.F]
        comptime Plan = _SelectionPlan[Operation.compact if Self.compact else Operation.count, Self.D, Self.Y]
        var proof = Plan(n, _guarded(self.pred.copy(), self.project.copy()), _facts(view))
        # A nonempty compact still needs the values at every matching
        # position. Only the selection plan can discharge that traversal.
        spec.hits = proof.known_count.copy()
        spec.needs_input = proof.needs_input
        return spec^

    def known(self, n: Int) raises -> Self.Out:
        comptime if Self.compact:
            debug_assert(n == 0)
            return rebind_var[Self.Out](List[Scalar[Self.Y]]())
        else:
            return rebind_var[Self.Out](n)

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        var values = List[Scalar[Self.Y]](length=len(job) if Self.compact else 0, fill=0)
        var q = job^.select(self.pred.copy(), self.project.copy())
        var n: Int
        if backend == .simd:
            n = _selection[.simd, Self.compact](q, values)
        else:
            n = _selection[.scalar, Self.compact](q, values)
        comptime if Self.compact:
            values.resize(n, 0)
            return rebind_var[Self.Out](values^)
        else:
            return rebind_var[Self.Out](n)


@fieldwise_init
struct _Reduce[P: ParallelMonoid](_Action):
    comptime Adapter[G: _Targets] = G.Reduce[Self.P]
    comptime Out = Self.P.Algebra.Value
    comptime D = _ScalarDType[Self.Out]
    var request: Reduction[Self.P]
    var allow_empty: Bool

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        if not self.allow_empty:
            _require_reduction(len(view))
        comptime size = size_of[Self.Out]()
        return _needs[Self.D, _pack_width[V, Self.D]()](view, size)

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        comptime assert V.Element == Self.Out
        return _reduce(job, self.request, backend)

def _rows[C: DType, Y: DType, scan: Bool](
    n: Int, rows: Int,
) raises -> _Needs:
    var width = _width(n, rows)
    var finals = rows * size_of[Scalar[C]]()
    return _Needs(False, False, True, finals if scan else 0,
                  finals + n * size_of[Scalar[Y]](), 0, None, True, width)


@fieldwise_init
struct _Prefix[P: ParallelMonoid, reverse: Bool, exclusive: Bool](_Action):
    comptime Adapter[G: _Targets] = G.Prefix[Self.P, Self.reverse, Self.exclusive]
    comptime D = _ScalarDType[Self.P.Algebra.Value]
    comptime Values = List[Scalar[Self.D]]
    comptime Out = Tuple[Self.Values, Self.Values]
    var request: Prefix[Self.P, Self.reverse, Self.exclusive]

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        return _rows[Self.D, Self.D, False](len(view), self.request.rows)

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
    comptime Adapter[G: _Targets] = G.Scan[Self.C, Self.X, Self.Y, Self.step, Self.reverse, Self.o]
    comptime c = _ScalarDType[Self.C]
    comptime y = _ScalarDType[Self.Y]
    comptime Out = _Recurrence[Self.C, Self.X, Self.Y, Self.step, Self.reverse].Out
    var request: Scan[Self.C, Self.X, Self.Y, Self.step, Self.reverse]
    var seeds: Span[Self.C, Self.o]

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        comptime assert _NativeScalar[Self.C] and _NativeScalar[Self.Y]
        if len(self.seeds) != self.request.rows:
            raise Error("scan requires one seed per sequence")
        return _rows[Self.c, Self.y, True](len(view), self.request.rows)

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


# Mojo resolves each native request to its precise action here. Public
# overloads only expose the selected result type and the original borrows.
def _action[N: _Node, L: Unary & Copyable, R: Unary & Copyable, costly: Bool](
    job: _Forked[N, L, R, costly], request: Dense,
) -> _Fork[L, R, costly]:
    return _Fork[L, R, costly](job.left.copy(), job.right.copy())


def _action[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: Copyable & Deinitable](
    job: _Query[N, P, F], request: T,
) -> _Select[P, F, T == Compact]:
    comptime assert T == Count or T == Compact
    return _Select[P, F, T == Compact](job.predicate.copy(), job.projection.copy())


def _action[P: ParallelMonoid](request: Reduction[P], allow_empty: Bool = False) -> _Reduce[P]:
    return _Reduce(request.copy(), allow_empty)


def _action[P: ParallelMonoid, reverse: Bool, exclusive: Bool](
    request: Prefix[P, reverse, exclusive],
) -> _Prefix[P, reverse, exclusive]:
    return _Prefix(request.copy())


def _action[
    C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
    step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool,
](request: Scan[C, X, Y, step, reverse], seeds: List[C]) -> _Scan[C, X, Y, step, reverse, origin_of(seeds[0])]:
    return _Scan(request.copy(), Span(seeds))
