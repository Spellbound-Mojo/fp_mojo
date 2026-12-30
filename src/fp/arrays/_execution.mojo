"""One synchronous array contract and its native scalar and SIMD implementations."""

from std.math import isfinite
from std.sys.info import size_of
from std.builtin.rebind import downcast, rebind_var
from fp.callables.protocols import Unary
from fp.algebra._parallel import ParallelMonoid
from fp.iteration._evaluation import _Evaluation
from fp.iteration._views import _Stride, _UnaryMap
from fp.iteration._selection import _Guarded, _guarded
from fp.iteration._selection_plan import _SelectionPlan, _SelectionOutput as Operation
from fp.iteration._view_facts import _facts
from fp.iteration._sources import _IndexedView, _SpanView
from fp.iteration._properties import _ScalarDType, _NativeScalar
from fp.iteration._placement import _Backend, _Cost, _Decision, _Placement
from fp.iteration._pack_policy import _prefer_packs
from fp.iteration._packs import _pack_width, _can_pack
from ._expression import ArrayBinding, Expression
from ._plan import Plan, _Node, _Query, _fits_axis, _Interval, _Forked
from ._terminals import Count, Compact, Dense, Reduction, Prefix, Scan, _width
from .indexed import Indexed, indexed
from .terminals import _dense, _selection, _selection_width, _reduce, _require_reduction, run as _host_run
from ._math import _unary_symbol
from ._staging import _Stager


@fieldwise_init
struct DenseCosts(Copyable):
    """Measured costs in one time unit. Execution rates are per result.

    Movement rates are per byte. Submission and completion are fixed costs
    for this operation, including the fixed overhead of any transfers.
    """
    var scalar: Float64
    var simd: Float64
    var device: Float64
    var upload: Float64
    var download: Float64
    var submit: Float64
    var wait: Float64

    def _validate(self) raises:
        var fields = (self.scalar, self.simd, self.device, self.upload, self.download, self.submit, self.wait)
        comptime for i in range(7):
            var x = fields[i]
            if x < 0 or not isfinite(x):
                raise Error("expected finite nonnegative costs")


@fieldwise_init
struct _Workload(Copyable):
    # The type names include the entire computation, terminal and static
    # sharing choice. They are local to this executable, never serialized.
    var target: String
    var plan: StaticString
    var action: StaticString
    var symbols: String
    var dtype: DType
    var length: Int
    var contiguous: Bool
    var upload: Int
    var download: Int
    var scratch: Int

    def matches(self, other: Self) -> Bool:
        return (
            self.length == other.length and self.contiguous == other.contiguous
            and self.upload == other.upload and self.download == other.download
            and self.scratch == other.scratch and self.dtype == other.dtype
            and self.symbols == other.symbols and self.target == other.target and self.plan == other.plan and self.action == other.action
        )


@fieldwise_init
struct _Sample(Copyable):
    var key: _Workload
    var rates: DenseCosts
    var compilation: Float64
    var scratch: Float64


struct Tuning(Movable):
    """Measurements local to one executor and its execution target.

    Set uses to the number of completed calls sharing a compilation.
    Each call still pays for its own transfers and completion. Set
    scratch_limit to the available temporary device bytes.
    """
    var uses: Int
    var scratch_limit: Int
    var _samples: List[_Sample]

    def __init__(out self):
        self.uses = 1
        self.scratch_limit = Int.max
        self._samples = List[_Sample]()

    def record(
        mut self, report: Report, rates: DenseCosts, *, compilation: Float64 = 0, scratch: Float64 = 0,
    ) raises:
        """Associate measured rates with a managed execution report.

        Args:
            report: Inspection of the same expression, device, size and layout.
            rates: Per-result and transfer rates in one unit of time.
            compilation: One-time compilation cost in the same unit.
            scratch: Cost per temporary device byte per call.

        Raises:
            Error: Missing workload or invalid rates.
        """
        if not report._workload:
            raise Error("calibration requires an identifiable managed workload")
        rates._validate()
        if compilation < 0 or scratch < 0 or not isfinite(compilation) or not isfinite(scratch):
            raise Error("expected finite nonnegative preparation costs")
        var sample = _Sample(report._workload.value().copy(), rates.copy(), compilation, scratch)
        for i in range(len(self._samples)):
            if self._samples[i].key.matches(sample.key):
                self._samples[i] = sample^
                return
        self._samples.append(sample^)

    def _lookup(self, key: _Workload) raises -> Optional[_Sample]:
        if self.uses < 1 or self.scratch_limit < 0:
            raise Error("expected positive reuse and a nonnegative scratch budget")
        for sample in self._samples:
            if sample.key.matches(key):
                return Optional(sample.copy())
        return None


enum _Exclusion:
    """First failed prerequisite for one implementation."""
    case eligible
    case layout
    case empty
    case context
    case storage
    case index_range
    case transfer
    case wait
    case residency
    case known


comptime Exclusion = _Exclusion
"""Why a backend was excluded, or eligible when available."""

comptime Backend = _Backend
"""The scalar, SIMD, device or unavailable outcome of placement."""


@fieldwise_init
struct Report(Copyable):
    """One immutable-by-convention inspection of a synchronous request.

    Byte counts describe the device candidate. Estimates are absent when
    no rates were supplied. For compaction, download bytes give the upper
    bound including the count. Only the chosen device path moves data or waits.
    """
    var decision: _Decision
    var scalar: Exclusion
    var simd: Exclusion
    var device: Exclusion
    var length: Int
    var upload_bytes: Int
    var download_bytes: Int
    var scratch_bytes: Int
    var resident: Bool
    var scalar_cost: Optional[Float64]
    var simd_cost: Optional[Float64]
    var device_cost: Optional[Float64]
    var known_count: Optional[Int]
    var calibrated: Bool
    var preparation_cost: Float64
    var movement_cost: Float64
    var _workload: Optional[_Workload]

    def waits(self) -> Bool:
        """Whether successful execution of this decision requires completion.

        Returns:
            True for a synchronous device result.
        """
        return self.decision.backend == .device

    def _require(self) raises -> _Decision:
        if self.decision.backend == .unavailable:
            raise Error("requested execution is unavailable")
        return self.decision.copy()


def _describe(
    n: Int, *, packs: Bool, var prefer: Bool, accelerator: Bool, storage: Bool,
    limit: Int, upload: Int, download: Int, resident: Bool, scratch: Int = 0,
    allow_transfer: Bool, allow_wait: Bool,
    costs: Optional[DenseCosts], force: Optional[_Backend],
    preparation: Float64 = 0, calibrated: Bool = False, encodable: Bool = True,
) raises -> Report:
    var exclusion = Exclusion.eligible
    if not n:
        exclusion = .empty
    elif not accelerator:
        exclusion = .context
    elif not encodable:
        exclusion = .layout
    elif not storage:
        exclusion = .storage
    elif not _fits_axis(limit):
        exclusion = .index_range
    elif not allow_transfer:
        exclusion = .transfer
    elif not allow_wait:
        exclusion = .wait
    var options = _Placement(
        device_input=False, device_output=False, queued=False, host=True,
        packs=packs, accelerator=exclusion == .eligible,
        allow_transfer=allow_transfer, allow_wait=allow_wait,
    )
    var cpu = Optional[_Cost]()
    var gpu = Optional[_Cost]()
    var scalar_cost = Optional[Float64]()
    var simd_cost = Optional[Float64]()
    var device_cost = Optional[Float64]()
    var movement: Float64 = 0
    if costs:
        ref rate = costs.value()
        rate._validate()
        scalar_cost = rate.scalar * Float64(n)
        simd_cost = rate.simd * Float64(n)
        prefer = rate.simd < rate.scalar
        var local = simd_cost.value() if options.simd and prefer else scalar_cost.value()
        cpu = _Cost(0, 0, local, 0, 0)
        gpu = _Cost(rate.upload * Float64(upload), rate.submit + preparation, rate.device * Float64(n),
                    rate.wait, rate.download * Float64(download))
        movement = gpu.value().input + gpu.value().output
        device_cost = gpu.value().total(1)
        if not isfinite(device_cost.value()) or not isfinite(scalar_cost.value()) or not isfinite(simd_cost.value()):
            raise Error("placement estimate overflowed")
    var decision = options.decide(prefer, cpu_cost=cpu, device_cost=gpu, force=force)
    return Report(decision^, .eligible, Exclusion.eligible if packs else Exclusion.layout,
                  exclusion, n, upload, download, scratch, resident,
                  scalar_cost^, simd_cost^, device_cost^, None, calibrated, preparation, movement, None)


def _write_host[B: ArrayBinding, dtype: DType, o: MutOrigin](
    host: Expression[B], target: Span[Scalar[dtype], o], backend: _Backend,
) raises:
    # Plan specialization hides the native view behind an associated
    # binding. Verify both equalities before restoring the span signature.
    comptime V = downcast[B._Source, _IndexedView]
    comptime assert B == Indexed[V] and V.Element == Scalar[dtype]
    _dense(rebind[Expression[Indexed[V]]](host), rebind[Span[V.Element, o]](target), backend)


trait _Source(Movable, Deinitable, Sized):
    comptime Host: ArrayBinding & Copyable
    comptime D: DType

    def _host(self) -> Self.Host: ...
    def _resident(self) -> Bool: ...
    def _stage[S: _Stager](self, mut store: S, i: Int, area: _Interval) raises -> S.Buffer[Self.D]: ...


@fieldwise_init
struct _Operand[dtype: DType, o: ImmOrigin, M: Movable & Deinitable = type_of(None)](_Source):
    comptime Host = Indexed[_SpanView[Scalar[Self.dtype], Self.o]]
    comptime D = Self.dtype
    var data: Span[Scalar[Self.dtype], Self.o]
    var mirror: Optional[Self.M]

    def __len__(self) -> Int:
        return len(self.data)

    def _host(self) -> Self.Host:
        return indexed(self.data)

    def _resident(self) -> Bool:
        return Bool(self.mirror)

    def _stage[S: _Stager](self, mut store: S, i: Int, area: _Interval) raises -> S.Buffer[Self.D]:
        return store.stage(i, self.data[area.start:area.stop], self.mirror)


def source[dtype: DType](xs: List[Scalar[dtype]]) -> _Operand[dtype, origin_of(xs[0])]:
    """Borrow a host list as one slot in a heterogeneous job.

    Parameters:
        dtype: Native scalar element type.

    Args:
        xs: Storage kept stable until execution returns.

    Returns:
        A descriptor borrowing the original storage.
    """
    return _Operand(Span(xs), Optional[type_of(None)]())


comptime _Host[X: _Source]: ArrayBinding & Copyable = X.Host


@fieldwise_init
struct _Needs(Copyable):
    var packs: Bool
    var prefer: Bool
    var fits: Bool
    var upload: Int
    var download: Int
    var scratch: Int
    var known: Optional[Int]


def _needs[V: _IndexedView, //, dtype: DType, w: SIMDLength, result: DType = dtype](
    view: V, download: Int, scratch: Int = 0, fits: Bool = True, upload: Int = 0,
) -> _Needs:
    var n = len(view)
    return _Needs(w > 1 and n >= w and _can_pack(view), _prefer_packs[dtype, w, result](n),
                  fits, upload, download, scratch, None)


trait _Targets:
    """Map a terminal to a native adapter without importing its implementation."""
    comptime Write[d: DType]: AnyType
    comptime Fork[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool]: AnyType
    comptime Select[P: Unary & Copyable, F: Unary & Copyable, compact: Bool]: AnyType
    comptime Reduce[P: ParallelMonoid]: AnyType
    comptime Prefix[P: ParallelMonoid, reverse: Bool, exclusive: Bool]: AnyType
    comptime Scan[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
    ]: AnyType


trait _Action(Movable, Deinitable):
    comptime Symbols: String = ""
    comptime Adapter[G: _Targets]: AnyType
    comptime Out: Movable & Deinitable

    def needs[V: _IndexedView](self, view: V) raises -> _Needs: ...

    def known(self, n: Int) raises -> Self.Out:
        raise Error("expected a selection proof")

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out: ...


@fieldwise_init
struct _Write[dtype: DType](_Action):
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


@fieldwise_init
struct _Select[P: Unary & Copyable, F: Unary & Copyable, compact: Bool](_Action):
    comptime Adapter[G: _Targets] = G.Select[Self.P, Self.F, Self.compact]
    comptime Symbols = _unary_symbol[Self.P]() + _unary_symbol[Self.F]()
    comptime Rule = _Guarded[Self.P, Self.F]
    comptime D = Self.Rule.Input
    comptime Y = Self.Rule.Output
    comptime Out = List[Scalar[Self.Y]] if Self.compact else Int
    var pred: Self.P
    var project: Self.F

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        comptime w = _selection_width[V, Self.Rule, Self.compact]()
        var n = len(view)
        var bytes = 8 + (n * size_of[Scalar[Self.Y]]() if Self.compact else 0)
        var spec = _needs[Self.D, w, Self.Y if Self.compact else Self.D](view, bytes)
        comptime assert Self.P.Arg == Self.F.Arg and Self.P.Out == Bool
        comptime assert Self.P.Error == Never and Self.F.Error == Never
        comptime Plan = _SelectionPlan[Operation.compact if Self.compact else Operation.count, Self.D, Self.Y]
        var proof = Plan(n, _guarded(self.pred.copy(), self.project.copy()), _facts(view))
        if not proof.needs_input:
            spec.known = proof.known_count.copy()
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

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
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
    _ = _width(n, rows)
    var scratch = 0
    var finals = rows * size_of[Scalar[C]]()
    return _Needs(False, False, True, finals if scan else 0,
                  finals + n * size_of[Scalar[Y]](), scratch, None)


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
    comptime Out = Tuple[List[Self.C], List[Self.Y]]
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


@fieldwise_init
struct _Settings(Copyable):
    var target: String
    var costs: Optional[DenseCosts]
    var force: Optional[_Backend]


def _known(ex: _Settings, length: Int, n: Int, resident: Bool) raises -> Report:
    # No values or callbacks are required. Charge no per-element work.
    var info = _describe(
        0, packs=False, prefer=False, accelerator=False, storage=False,
        limit=0, upload=0, download=0, resident=resident, allow_transfer=False,
        allow_wait=False, costs=ex.costs, force=ex.force,
    )
    info.device = Exclusion.known
    info.simd = Exclusion.known
    info.length = length
    info.known_count = n
    return info^


struct _Inputs[*Xs: _Source]:
    comptime Binding[N: _Node] = N.Bound[*Self.Xs.Map[_Host]()]
    comptime Result[N: _Node] = _ScalarDType[Self.Binding[N].Element]

    @staticmethod
    def host[N: _Node, *Bs: ArrayBinding & Copyable](
        job: N, args: VariadicPack[False, *Self.Xs], *bound: *Bs,
    ) raises -> Expression[Self.Binding[N]]:
        # Extend the native variadic pack one descriptor at a time, retaining
        # each span's independent origin across the binding boundary.
        comptime i = Bs.length
        comptime if i == Self.Xs.length:
            comptime assert Self.Binding[N] == N.Bound[*Bs]
            return rebind_var[Expression[Self.Binding[N]]](job._bind[*Bs](bound))
        else:
            return Self.host(job, args, *bound, args[i]._host())

    @staticmethod
    def inspect[E: Execution, N: _Node, A: _Action](
        ex: E, job: N, action: A, args: VariadicPack[False, *Self.Xs],
    ) raises -> Report:
        var (report, _) = Self._prepare(ex, job, action, args)
        return report^

    @staticmethod
    def _prepare[E: Execution, N: _Node, A: _Action](
        ex: E, job: N, action: A, args: VariadicPack[False, *Self.Xs],
    ) raises -> Tuple[Report, Expression[Self.Binding[N]]]:
        # A host execution consumes exactly the binding used to validate
        # the domain and inspect demand. Its origins still belong to args.
        var policy = ex._settings()
        var host = Self.host(job, args)
        var limit = job._index_limit()
        var upload = 0
        var resident = False
        comptime for i in range(Self.Xs.length):
            comptime if N.Uses[i]:
                limit = max(limit, len(args[i]))
                if args[i]._resident():
                    resident = True
                else:
                    var area = job._demand[i](_Stride(0, len(host), 1))
                    upload += len(area) * size_of[Scalar[Self.Xs[i].D]]()
        comptime V = downcast[Self.Binding[N]._Source, _IndexedView]
        comptime assert Self.Binding[N] == Indexed[V]
        var spec = action.needs(rebind[Indexed[V]](host._binding)._view)
        if spec.known and (not policy.force or policy.force.value() == .scalar):
            return (_known(policy, len(host), spec.known.value(), resident), host^)
        comptime if E._Admits[N, A]:
            ex._size(action, len(host), spec)
        comptime plan = reflect[N].name()
        comptime terminal = reflect[A].name()
        comptime identifiable = (
            "?" not in N.Symbols and "?" not in A.Symbols
            and (A.Symbols != "" or "<unprintable>" not in reflect[A].name())
        )
        var key = _Workload(
            policy.target.copy(), plan, terminal, N.Symbols + A.Symbols, Self.Result[N],
            len(host), _can_pack(rebind[Indexed[V]](host._binding)._view),
            upload + spec.upload, spec.download, spec.scratch,
        )
        ref tuning = ex._tuning()
        var sample = tuning._lookup(key)
        # The workload is usable only if each function is identifiable.
        var preparation: Float64 = 0
        var calibrated = identifiable and Bool(sample) and not policy.costs
        if calibrated:
            ref measurement = sample.value()
            policy.costs = measurement.rates.copy()
            preparation = measurement.compilation / Float64(tuning.uses) + measurement.scratch * Float64(spec.scratch)
        var info = _describe(
            len(host), packs=spec.packs, prefer=spec.prefer, accelerator=policy.target != "cpu",
            storage=spec.fits and spec.scratch <= tuning.scratch_limit, limit=limit,
            upload=key.upload, download=key.download, scratch=key.scratch, resident=resident,
            allow_transfer=True, allow_wait=True, costs=policy.costs, force=policy.force,
            preparation=preparation, calibrated=calibrated, encodable=E._Admits[N, A],
        )
        comptime if identifiable:
            info._workload = key^
        return (info^, host^)

    @staticmethod
    def run[E: Execution, N: _Node, A: _Action](
        mut ex: E, job: N, action: A, args: VariadicPack[False, *Self.Xs],
    ) raises -> A.Out:
        var (info, host) = Self._prepare(ex, job, action, args)
        var choice = info._require()
        if info.known_count:
            return action.known(info.known_count.value())
        # A runtime choice cannot protect an ill-formed tensor signature.
        comptime if E._Admits[N, A]:
            if choice.backend == .device:
                return ex._launch[N, A, *Self.Xs](job, action, args, info.length)
        comptime V = downcast[Self.Binding[N]._Source, _IndexedView]
        comptime assert Self.Binding[N] == Indexed[V]
        return action.host(rebind_var[Expression[Indexed[V]]](host^), choice.backend)


trait Execution(Movable, Deinitable):
    """Common synchronous interface for independent scalar array plans.

    Use this bound in generic clients. Host-only execution requires no
    device libraries. Accelerator execution requires portable stages.
    """

    comptime _Admits[N: _Node, A: _Action]: Bool = False

    def _settings(self) raises -> _Settings: ...
    def _tuning(ref self) -> ref[self] Tuning: ...

    def _size[A: _Action](self, action: A, n: Int, mut spec: _Needs) raises:
        pass

    def _launch[N: _Node, A: _Action, *Xs: _Source](
        mut self, job: N, action: A, args: VariadicPack[False, *Xs], n: Int,
    ) raises -> A.Out:
        raise Error("executor has no accelerator")

    def explain[N: _Node, *Xs: _Source](
        self, job: Plan[N], request: Dense, *args: *Xs,
    ) raises -> Report:
        """Plan a host result with one source per slot.

        Parameters:
            N: The inferred plan structure.
            Xs: The native descriptors for each input.

        Args:
            job: A reusable computation.
            request: The requested result.
            args: Borrowed sources in slot order.

        Returns:
            The placement decision, exclusions and candidate byte counts.

        Raises:
            Error: The job, input domain or configuration is invalid.
        """
        return _Inputs[*Xs].inspect(self, job._node, _Write[_Inputs[*Xs].Result[N]](), args)

    def run[N: _Node, *Xs: _Source](
        mut self, job: Plan[N], request: Dense, *args: *Xs,
    ) raises -> List[Scalar[_Inputs[*Xs].Result[N]]]:
        """Return an owned result. Reserve staging only on the device path.

        Parameters:
            N: The inferred plan structure.
            Xs: The native descriptors for each input.

        Args:
            job: A reusable computation.
            request: The requested result.
            args: Borrowed sources in slot order.

        Returns:
            An independent host list of computed values.

        Raises:
            Error: Validation, placement, submission or completion failed.
        """
        comptime Inputs = _Inputs[*Xs]
        return Inputs.run(self, job._node, _Write[Inputs.Result[N]](), args)

    def explain[N: _Node, dtype: DType](
        self, job: Plan[N], request: Dense, xs: List[Scalar[dtype]],
    ) raises -> Report:
        """Plan a completed host result without reserving buffers."""
        return self.explain(job, request, source(xs))

    def run[N: _Node, dtype: DType](
        mut self, job: Plan[N], request: Dense, xs: List[Scalar[dtype]],
    ) raises -> List[Scalar[_Inputs[_Operand[dtype, origin_of(xs[0])]].Result[N]]]:
        """Run a single-input job on a borrowed host list."""
        return self.run(job, request, source(xs))

    def explain[N: _Node, L: Unary & Copyable, R: Unary & Copyable, costly: Bool, *Xs: _Source](
        self, job: _Forked[N, L, R, costly], request: Dense, *args: *Xs,
    ) raises -> Report:
        """Plan both consumers, including shared temporary storage."""
        var action = _Fork[L, R, costly](job.left.copy(), job.right.copy())
        return _Inputs[*Xs].inspect(self, job.parent, action, args)

    def run[N: _Node, L: Unary & Copyable, R: Unary & Copyable, costly: Bool, *Xs: _Source](
        mut self, job: _Forked[N, L, R, costly], request: Dense, *args: *Xs,
    ) raises -> _Fork[L, R, costly].Out:
        """Return two separately owned dense outputs in branch order."""
        var action = _Fork[L, R, costly](job.left.copy(), job.right.copy())
        return _Inputs[*Xs].run(self, job.parent, action, args)

    def explain[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: Copyable & Deinitable, *Xs: _Source](
        self, job: _Query[N, P, F], request: T, *args: *Xs,
    ) raises -> Report:
        """Plan or evaluate a guarded count or stable projection."""
        comptime assert T == Count or T == Compact
        var action = _Select[P, F, T == Compact](job.predicate.copy(), job.projection.copy())
        return _Inputs[*Xs].inspect(self, job.parent, action, args)

    def run[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: Copyable & Deinitable, *Xs: _Source](
        mut self, job: _Query[N, P, F], request: T, *args: *Xs,
    ) raises -> _Select[P, F, T == Compact].Out:
        """Plan or evaluate a guarded count or stable projection."""
        comptime assert T == Count or T == Compact
        var action = _Select[P, F, T == Compact](job.predicate.copy(), job.projection.copy())
        return _Inputs[*Xs].run(self, job.parent, action, args)

    def explain[
        N: _Node, P: ParallelMonoid, *Xs: _Source,
    ](
        self, job: Plan[N], request: Reduction[P], *args: *Xs,
    ) raises -> Report:
        """Plan a reduction over independent input slots."""
        var action = _Reduce[P](request.copy())
        return _Inputs[*Xs].inspect(self, job._node, action, args)

    def run[
        N: _Node, P: ParallelMonoid, *Xs: _Source,
    ](
        mut self, job: Plan[N], request: Reduction[P], *args: *Xs,
    ) raises -> P.Algebra.Value:
        """Evaluate a reduction over independent input slots."""
        var action = _Reduce[P](request.copy())
        return _Inputs[*Xs].run(self, job._node, action, args)

    def explain[
        N: _Node, P: ParallelMonoid, reverse: Bool, exclusive: Bool, *Xs: _Source,
    ](
        self, job: Plan[N], request: Prefix[P, reverse, exclusive], *args: *Xs,
    ) raises -> Report:
        """Plan a prefix over independent input slots."""
        var action = _Prefix[P, reverse, exclusive](request.copy())
        return _Inputs[*Xs].inspect(self, job._node, action, args)

    def run[
        N: _Node, P: ParallelMonoid, reverse: Bool, exclusive: Bool, *Xs: _Source,
    ](
        mut self, job: Plan[N], request: Prefix[P, reverse, exclusive], *args: *Xs,
    ) raises -> _Prefix[P, reverse, exclusive].Out:
        """Evaluate a prefix over independent input slots."""
        var action = _Prefix[P, reverse, exclusive](request.copy())
        return _Inputs[*Xs].run(self, job._node, action, args)

    def explain[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, *Xs: _Source,
    ](
        self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: List[C], *args: *Xs,
    ) raises -> Report:
        """Plan a scan over independent input slots."""
        var action = _Scan[C, X, Y, step, reverse, origin_of(seeds[0])](request.copy(), Span(seeds))
        return _Inputs[*Xs].inspect(self, job._node, action, args)

    def run[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, *Xs: _Source,
    ](
        mut self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: List[C], *args: *Xs,
    ) raises -> Tuple[List[C], List[Y]]:
        """Evaluate a scan over independent input slots."""
        var action = _Scan[C, X, Y, step, reverse, origin_of(seeds[0])](request.copy(), Span(seeds))
        return _Inputs[*Xs].run(self, job._node, action, args)

    def explain[N: _Node, *Xs: _Source](
        self, job: Plan[N], request: Count, *args: *Xs,
    ) raises -> Report:
        """Validate the complete domain and derive its length without reading."""
        var settings = self._settings()
        var n = len(_Inputs[*Xs].host(job._node, args))
        return _known(settings, n, n, False)

    def run[N: _Node, *Xs: _Source](
        mut self, job: Plan[N], request: Count, *args: *Xs,
    ) raises -> Int:
        """Return the length of a dense plan without running its stages."""
        var info = self.explain(job, request, *args)
        _ = info._require()
        return info.length


struct Executor(Execution):
    """Place synchronous array jobs on scalar or SIMD host execution."""
    var costs: Optional[DenseCosts]
    var tuning: Tuning
    var force: Optional[_Backend]

    def _tuning(ref self) -> ref[self] Tuning:
        return self.tuning

    def __init__(
        out self, *, var costs: Optional[DenseCosts] = None, var force: Optional[_Backend] = None,
    ):
        self.costs = costs^
        self.force = force^
        self.tuning = Tuning()

    def _settings(self) raises -> _Settings:
        return _Settings("cpu", self.costs.copy(), self.force.copy())
