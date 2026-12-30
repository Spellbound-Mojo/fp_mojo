"""One synchronous array contract and its native scalar and SIMD implementations."""

from std.collections import Array
from std.math import isfinite
from std.sys.info import size_of
from std.builtin.rebind import downcast, rebind_var
from fp._internal.measurement import _measure, _calls
from fp.callables.protocols import Unary
from fp.algebra._parallel import ParallelMonoid
from fp.iteration._advance import _OwnedElement
from fp.iteration._views import _Stride
from fp.iteration._sources import _IndexedView, _SpanView
from fp.iteration._properties import _ScalarDType
from fp.iteration._placement import _Backend, _Cost, _Decision, _Estimates, _Exclusion, _Placement
from fp.iteration._packs import _can_pack
from ._calibration import _Accesses, _Coverage, _EstimateSource, _Identity, _Dimensions, _Workload, _Bracket, _Evidence, _blend
from ._expression import ArrayBinding, Expression
from ._plan import _DemandObserver, Plan, _Node, _Query, _fits_axis, _Interval, _Forked, ArrayJob, _Natural
from ._terminals import _Seeded, _Result, _Direct, _GuardRequest, Count, Compact, Dense, Reduction, Prefix, Scan
from .indexed import Indexed, indexed
from ._staging import _Stager
from ._actions import _Action, _Length, _Needs, _Write, _Into, _Select, _Fork, _Reduce, _Prefix, _Scan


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

    @staticmethod
    def _completed(length: Int, scalar: Float64, simd: Float64, device: Float64) -> Self:
        # Submission, movement and waits are already in completed times.
        var n = Float64(length)
        return Self(scalar / n, simd / n, device / n, 0, 0, 0, 0)

    def _between(self, other: Self, fixed: Float64, execution: Float64) -> Self:
        return Self(
            _blend(self.scalar, other.scalar, execution),
            _blend(self.simd, other.simd, execution),
            _blend(self.device, other.device, execution),
            _blend(self.upload, other.upload, fixed),
            _blend(self.download, other.download, fixed),
            _blend(self.submit, other.submit, fixed),
            _blend(self.wait, other.wait, fixed),
        )

    def _validate(self) raises:
        var fields = (self.scalar, self.simd, self.device, self.upload, self.download, self.submit, self.wait)
        comptime for i in range(7):
            var x = fields[i]
            if x < 0 or not isfinite(x):
                raise Error("expected finite nonnegative costs")


@fieldwise_init
struct _Sample(Copyable):
    var size: _Dimensions
    var rates: DenseCosts
    var compilation: Float64
    var scratch: Float64
    var coverage: _Coverage


@fieldwise_init
struct _Series(Movable):
    """Store the common workload once and keep measurements in length order."""
    var key: _Workload
    var points: List[_Sample]

    def position(self, length: Int) -> Int:
        var lo = 0
        var hi = len(self.points)
        while lo < hi:
            var mid = lo + (hi - lo) // 2
            if self.points[mid].size.length < length:
                lo = mid + 1
            else:
                hi = mid
        return lo


struct Tuning(Movable):
    """Measurements local to one executor and its execution target.

    Set uses to the number of completed calls sharing a compilation.
    Each call still pays for its own transfers and completion. Set
    scratch_limit to the available temporary device bytes. Set interpolate
    to True to estimate between compatible measured lengths. It defaults
    to False. Record comparable workloads on the same executor.
    """
    var uses: Int
    var scratch_limit: Int
    var interpolate: Bool
    var _series: List[_Series]

    def __init__(out self):
        self.interpolate = False
        self.uses = 1
        self.scratch_limit = Int.max
        self._series = List[_Series]()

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
        self._record(report._workload(), rates, compilation, scratch, .supplied)

    def _record(
        mut self, key: _Workload, rates: DenseCosts, compilation: Float64, scratch: Float64, coverage: _Coverage,
    ) raises:
        rates._validate()
        if compilation < 0 or scratch < 0 or not isfinite(compilation) or not isfinite(scratch):
            raise Error("expected finite nonnegative preparation costs")
        var sample = _Sample(key.size.copy(), rates.copy(), compilation, scratch, coverage)
        var (group, i, exact) = self._locate(key)
        if group == len(self._series):
            self._series.append(_Series(key.copy(), List[_Sample]()))
        ref points = self._series[group].points
        if exact:
            points[i] = sample^
        else:
            points.insert(i, sample^)

    def _locate(self, key: _Workload) -> Tuple[Int, Int, Bool]:
        for group in range(len(self._series)):
            ref series = self._series[group]
            if series.key.compatible(key):
                var i = series.position(key.size.length)
                # Keep a different geometry at the same length separate.
                if i < len(series.points) and series.points[i].size.length == key.size.length:
                    if not series.points[i].size.matches(key.size):
                        continue
                    return (group, i, True)
                return (group, i, False)
        return (len(self._series), 0, False)

    def _estimate(self, mut evidence: _Evidence, mut costs: Optional[DenseCosts]) -> Float64:
        ref key = evidence.key
        var (group, i, exact) = self._locate(key)
        if group == len(self._series):
            return 0
        ref points = self._series[group].points
        var compilation: Float64
        var scratch: Float64
        if exact:
            ref sample = points[i]
            evidence.coverage = sample.coverage
            costs = sample.rates.copy()
            compilation = sample.compilation
            scratch = sample.scratch
        elif self.interpolate and key.scalable and i > 0 and i < len(points):
            ref a = points[i-1]
            ref b = points[i]
            # End-to-end ns and user-supplied units are independent.
            if a.coverage != b.coverage:
                return 0
            evidence.coverage = a.coverage
            var bounds = _Bracket(a.size.length, b.size.length)
            var (fixed, execution) = bounds.weights(key.size.length)
            costs = a.rates._between(b.rates, fixed, execution)
            compilation = _blend(a.compilation, b.compilation, fixed)
            scratch = _blend(a.scratch, b.scratch, fixed)
            evidence.interval = (bounds.start, bounds.stop)
        else:
            return 0
        return compilation / Float64(self.uses) + scratch * Float64(key.size.scratch)

    def _validate(self) raises:
        if self.uses < 1 or self.scratch_limit < 0:
            raise Error("expected positive reuse and a nonnegative scratch budget")


comptime Costs = DenseCosts
"""Shared execution, transfer and completion rates for all managed requests."""


comptime EstimateSource = _EstimateSource
"""Origin of placement costs. Cases are absent, supplied, exact and interpolated."""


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
    var _evidence: Optional[_Evidence]

    def estimate_source(self) -> EstimateSource:
        """Identify the costs considered during inspection.

        Returns:
            The source of the estimates, independent of forced execution.
        """
        if self.calibrated:
            return .exact
        if self.interpolation_bounds():
            return .interpolated
        return .supplied if self.scalar_cost else .absent

    def interpolation_bounds(self) -> Optional[Tuple[Int, Int]]:
        """Inspect the evidence used for a length estimate.

        Returns:
            The two measured input lengths for interpolation, otherwise None.
        """
        if self._evidence:
            return self._evidence.value().interval.copy()
        return None

    def proven_count(self) -> Optional[Int]:
        """Read a proven count without evaluating the selection.

        Returns:
            The proven number of matches or a dense count, when known.
            A nonempty compact still needs its projected values.
        """
        if self.known_count:
            return self.known_count.copy()
        if self._evidence:
            return self._evidence.value().key.hits.copy()
        return None

    def waits(self) -> Bool:
        """Whether successful execution of this decision requires completion.

        Returns:
            True for a synchronous device result.
        """
        return self.decision.backend == .device

    def _workload(ref self) raises -> ref[self._evidence.value().key] _Workload:
        if not self._evidence or not self._evidence.value().recordable:
            raise Error("calibration requires an identifiable managed workload")
        return self._evidence.value().key

    def _require(self) raises -> _Decision:
        if self.decision.backend == .unavailable:
            raise Error("requested execution is unavailable")
        return self.decision.copy()


def _describe(
    n: Int, *, packs: Bool, prefer: Bool, accelerator: Bool, storage: Bool,
    limit: Int, upload: Int, download: Int, resident: Bool, scratch: Int = 0,
    allow_transfer: Bool, allow_wait: Bool,
    costs: Optional[DenseCosts], force: Optional[_Backend],
    coverage: _Coverage = .supplied, preparation: Float64 = 0, calibrated: Bool = False, encodable: Bool = True,
) raises -> Report:
    # A mirror saves an upload. A host copy is still current, and the
    # result must reach the host even when all inputs have mirrors.
    var options = _Placement(
        device_input=False, device_output=False, queued=False, host=True,
        packs=packs, accelerator=accelerator, empty=not n, encodable=encodable,
        storage=storage, indexable=_fits_axis(limit),
        allow_transfer=allow_transfer, allow_wait=allow_wait,
    )
    var estimates = _Estimates(prefer)
    var movement: Float64 = 0
    if costs:
        ref rate = costs.value()
        rate._validate()
        var gpu = _Cost(rate.upload * Float64(upload), rate.submit + preparation, rate.device * Float64(n),
                        rate.wait, rate.download * Float64(download))
        movement = gpu.input + gpu.output
        estimates.price(n, rate.scalar, rate.simd, gpu)
        if not (isfinite(estimates.device.value()) and isfinite(estimates.scalar.value())
                and isfinite(estimates.simd.value())):
            raise Error("placement estimate overflowed")
        # A later scratch budget may admit a previously unavailable GPU.
        # Only measured candidates have a price, even after a policy change.
        if coverage != .supplied:
            if not options.simd:
                estimates.simd = None
            if coverage == .host:
                estimates.device = None
    var decision = options.decide(estimates, force=force)
    return Report(decision^, .eligible, Exclusion.eligible if options.simd else Exclusion.layout,
                  options.device_exclusion, n, upload, download, scratch, resident,
                  estimates.scalar.copy(), estimates.simd.copy(), estimates.device.copy(),
                  None, calibrated, preparation, movement, None)


trait ArraySource(Movable, Deinitable, Sized):
    """A borrowed slot descriptor returned by source, with or without a mirror.

    Use this bound for generic clients that accept either descriptor.
    D is the scalar dtype. Keep the underlying storage stable through
    each synchronous call. Device staging is internal to the executor.
    """
    comptime Host: ArrayBinding & Copyable
    comptime D: DType

    def _host(self) -> Self.Host: ...
    def _resident(self) -> Bool: ...
    def _stage[S: _Stager](self, mut store: S, i: Int, area: _Interval) raises -> S.Buffer[Self.D]: ...


@fieldwise_init
struct _Operand[dtype: DType, o: ImmOrigin, M: Movable & Deinitable = type_of(None)](ArraySource):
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


def source[dtype: DType, o: ImmOrigin](xs: Span[Scalar[dtype], o]) -> _Operand[dtype, o]:
    """Borrow the exact contiguous host range as one scalar slot."""
    return _Operand(xs, Optional[type_of(None)]())


def source[dtype: DType](xs: List[Scalar[dtype]]) -> _Operand[dtype, origin_of(xs[0])]:
    """Borrow a host list as one slot in a heterogeneous job.

    Parameters:
        dtype: Native scalar element type.

    Args:
        xs: Storage kept stable until execution returns.

    Returns:
        A descriptor borrowing the original storage.
    """
    return source(Span(xs))


comptime _Host[X: ArraySource]: ArrayBinding & Copyable = X.Host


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


@fieldwise_init
struct _AccessLog(_DemandObserver):
    var inputs: _Accesses
    var dtype: DType
    var resident: Bool

    def observe(mut self, domain: _Stride):
        self.inputs.record(self.dtype, self.resident, domain.start, domain.step)

    def take(deinit self) -> _Accesses:
        return self.inputs^


struct _Resources[slots: Int, Layout: Copyable & Deinitable](Movable):
    """Per-call storage facts. The backend owns the native terminal layout."""
    var domain: _Stride
    var areas: Array[_Interval, Self.slots]
    var layout: Optional[Self.Layout]

    def __init__(out self, length: Int):
        self.domain = _Stride(0, length, 1)
        self.areas = Array[_Interval, Self.slots](fill=_Interval(0, 0))
        self.layout = None


struct _Inputs[*Xs: ArraySource]:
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
        var (report, _, _) = Self._prepare(ex, job, action, args)
        return report^

    @staticmethod
    def _prepare[E: Execution, N: _Node, A: _Action](
        ex: E, job: N, action: A, args: VariadicPack[False, *Self.Xs],
        candidate: Optional[_Backend] = None,
    ) raises -> Tuple[Report, Expression[Self.Binding[N]], _Resources[Self.Xs.length, E._Layout[A]]]:
        # A host execution consumes exactly the binding used to validate
        # the domain and inspect demand. Its origins still belong to args.
        var policy = ex._settings()
        if candidate:
            policy.force = candidate.copy()
        var host = Self.host(job, args)
        var resources = _Resources[Self.Xs.length, E._Layout[A]](len(host))
        var limit = job._index_limit()
        var upload = 0
        var resident = False
        var log = _AccessLog(_Accesses(), Self.Result[N], False)
        comptime for i in range(Self.Xs.length):
            comptime if N.Uses[i]:
                limit = max(limit, len(args[i]))
                log.dtype = Self.Xs[i].D
                log.resident = args[i]._resident()
                var area = job._demand[i](resources.domain, log)
                if log.resident:
                    # A current mirror retains original coordinates.
                    resources.areas[i] = _Interval(0, len(args[i]))
                    resident = True
                else:
                    resources.areas[i] = area^
                    upload += len(resources.areas[i]) * size_of[Scalar[Self.Xs[i].D]]()
        comptime V = downcast[Self.Binding[N]._Source, _IndexedView]
        comptime assert Self.Binding[N] == Indexed[V]
        var spec = action.needs(rebind[Indexed[V]](host._binding)._view)
        if not spec.needs_input and (not policy.force or policy.force.value() == .scalar):
            return (_known(policy, len(host), spec.hits.value(), resident), host^, resources^)
        comptime if E._Admits[N, A]:
            resources.layout = ex._size(action, len(host), spec)
        comptime plan = reflect[N].name()
        comptime terminal = reflect[A].name()
        comptime identifiable = (
            "?" not in N.Symbols and "?" not in A.Symbols
            and (A.Symbols != "" or "<unprintable>" not in reflect[A].name())
        )
        var identity = _Identity(
            policy.target.copy(), plan, terminal, N.Symbols + A.Symbols, Self.Result[N],
            _can_pack(rebind[Indexed[V]](host._binding)._view),
        )
        var size = _Dimensions(len(host), upload + spec.upload, spec.download, spec.scratch)
        var scalable = len(host) > 1 and spec.width == len(host)
        var key = _Workload(identity^, size.copy(), log^.take(), scalable, spec.packs, spec.hits.copy())
        var evidence = _Evidence(key^, identifiable, .supplied, None)
        ref tuning = ex._tuning()
        tuning._validate()
        var preparation: Float64 = 0
        var calibrated = False
        if identifiable and not policy.costs:
            preparation = tuning._estimate(evidence, policy.costs)
            calibrated = Bool(policy.costs) and not evidence.interval
        var info = _describe(
            len(host), packs=spec.packs, prefer=spec.prefer, accelerator=policy.target != "cpu",
            storage=spec.fits and spec.scratch <= tuning.scratch_limit, limit=limit,
            upload=size.upload, download=size.download, scratch=size.scratch, resident=resident,
            allow_transfer=True, allow_wait=True, costs=policy.costs, force=policy.force,
            coverage=evidence.coverage, preparation=preparation, calibrated=calibrated, encodable=E._Admits[N, A],
        )
        info._evidence = evidence^
        return (info^, host^, resources^)

    @staticmethod
    def run[E: Execution, N: _Node, A: _Action](
        mut ex: E, job: N, action: A, args: VariadicPack[False, *Self.Xs],
        candidate: Optional[_Backend] = None,
    ) raises -> A.Out:
        var (info, host, resources) = Self._prepare(ex, job, action, args, candidate)
        var choice = info._require()
        if info.known_count:
            return action.known(info.known_count.value())
        # A runtime choice cannot protect an ill-formed tensor signature.
        comptime if E._Admits[N, A]:
            if choice.backend == .device:
                return ex._launch[N, A, *Self.Xs](job, action, args, resources)
        comptime V = downcast[Self.Binding[N]._Source, _IndexedView]
        comptime assert Self.Binding[N] == Indexed[V]
        return action.host(rebind_var[Expression[Indexed[V]]](host^), choice.backend)

    @staticmethod
    def calibrate[E: Execution, N: _Node, A: _Action](
        mut ex: E, job: N, action: A, args: VariadicPack[False, *Self.Xs],
    ) raises -> Report:
        var info = Self.inspect(ex, job, action, args)
        var choice = info._require()
        if info.known_count or not info.length:
            return info^
        if choice.reason == .override:
            raise Error("clear the forced backend before comparing candidates")
        ref key = info._workload()
        var calls = _calls(info.length)

        def elapsed(mut executor: E, backend: _Backend) raises {imm job, imm action, imm args, imm calls} -> Float64:
            def complete(mut target: E) raises {imm job, imm action, imm args, imm backend} -> A.Out:
                return Self.run(target, job, action, args, Optional(backend))

            var (timing, _) = _measure(executor, complete, calls)
            return timing.warm

        var scalar = elapsed(ex, .scalar)
        var simd = elapsed(ex, .simd) if info.simd == .eligible else 0.0
        var gpu = info.device == .eligible
        var device = elapsed(ex, .device) if gpu else 0.0
        var rates = DenseCosts._completed(info.length, scalar, simd, device)
        ex._tuning()._record(key, rates, 0, 0, _Coverage.device if gpu else _Coverage.host)
        return Self.inspect(ex, job, action, args)


# Use the native binding to derive the owned result, even before a list
# has been borrowed. The temporary exists only in type_of. Every actual
# descriptor is formed from its caller's storage by apply below.
comptime _List[X: Movable & Deinitable] = List[Scalar[_ScalarDType[_OwnedElement[X]]]]
comptime _Descriptor[X: Movable & Deinitable]: ArraySource = (
    downcast[X, ArraySource] if conforms_to(X, ArraySource) else type_of(source(_List[X]()))
)


# Inspection borrows the executor immutably. Run and calibration borrow
# it mutably. Preserve that distinction while adapting the input pack.
trait _Invocation(Movable, Deinitable):
    comptime Out[A: _Result]: Movable & Deinitable

    def dispatch[J: ArrayJob, A: _Result, *Xs: Movable & Deinitable](
        deinit self, job: J, action: A, *args: *Xs,
    ) raises -> Self.Out[A]:
        return _Arguments[*Xs].apply[0](self^, job._producer(), action, *args)

    def natural[J: ArrayJob, *Xs: Movable & Deinitable](
        deinit self, job: J, *args: *Xs,
    ) raises -> Self.Out[J._Default[_Arguments[*Xs]]]:
        comptime A = J._Default[_Arguments[*Xs]]
        var request = job._natural[_Arguments[*Xs]]()
        comptime if conforms_to(A, _Seeded):
            # Preserve the original seed borrow while adapting only the slots.
            comptime S = downcast[A, _Seeded]
            comptime assert Xs.length > 0, "expected a scan seed list or span first"
            comptime if conforms_to(Xs[0], _SpanInput):
                ref seeds = rebind[downcast[Xs[0], _SpanInput]](args[0])
                return rebind_var[Self.Out[A]](seeds._fp_scan(self^, job._producer(), request, *args))
            else:
                comptime assert Xs[0] == List[S.Carry], "expected a scan seed list or span first"
                var seeds = Span(rebind[List[S.Carry]](args[0]))
                return rebind_var[Self.Out[A]](seeds._fp_scan(self^, job._producer(), request, *args))
        else:
            return self^.dispatch(job, request, *args)

    def direct[N: _Node, T: _Direct, *Xs: Movable & Deinitable](
        deinit self, job: Plan[N], request: T, *args: *Xs,
    ) raises -> Self.Out[_Arguments[*Xs].Direct[N, T]]:
        return self^.dispatch(job, _Arguments[*Xs].Direct[N, T](), *args)

    def invoke[N: _Node, A: _Result, *Ss: ArraySource](
        mut self, job: N, action: A, *sources: *Ss,
    ) raises -> Self.Out[A]: ...


@fieldwise_init
struct _Inspect[E: Execution, o: ImmOrigin](_Invocation):
    comptime Out[A: _Result] = Report
    var ex: Pointer[Self.E, Self.o]

    def invoke[N: _Node, A: _Result, *Ss: ArraySource](
        mut self, job: N, action: A, *sources: *Ss,
    ) raises -> Report:
        comptime if A == _Length:
            var settings = self.ex[]._settings()
            var n = len(_Inputs[*Ss].host(job, sources))
            return _known(settings, n, n, False)
        else:
            return _Inputs[*Ss].inspect(self.ex[], job, rebind[downcast[A, _Action]](action), sources)


@fieldwise_init
struct _Evaluate[measure: Bool, E: Execution, o: MutOrigin](_Invocation):
    comptime Out[A: _Result] = Report if Self.measure else A.Out
    var ex: Pointer[Self.E, Self.o]

    def invoke[N: _Node, A: _Result, *Ss: ArraySource](
        mut self, job: N, action: A, *sources: *Ss,
    ) raises -> Self.Out[A]:
        comptime if A == _Length:
            var read = _Inspect(Pointer(to=self.ex[]))
            var info = read.invoke(job, action, *sources)
            _ = info._require()
            comptime if Self.measure:
                return rebind_var[Self.Out[A]](info^)
            else:
                return rebind_var[Self.Out[A]](info.length)
        else:
            comptime T = downcast[A, _Action]
            comptime if Self.measure:
                return rebind_var[Self.Out[A]](_Inputs[*Ss].calibrate(self.ex[], job, rebind[T](action), sources))
            else:
                return rebind_var[Self.Out[A]](_Inputs[*Ss].run(self.ex[], job, rebind[T](action), sources))


# Mojo 1.3 rejects passing a VariadicPack alongside a span borrowed from
# one of its lists. Keep the original arguments variadic while adapting
# each slot, then prepend the borrowed descriptors in reverse call order.
# Each pointer stays inside the call that created its descriptor.
@fieldwise_init
struct _Slot[I: _Invocation, S: ArraySource, o: ImmOrigin](_Invocation):
    comptime Out[A: _Result] = Self.I.Out[A]
    var operation: Self.I
    var item: ImmPointer[Self.S, Self.o]

    def invoke[N: _Node, A: _Result, *Ss: ArraySource](
        mut self, job: N, action: A, *sources: *Ss,
    ) raises -> Self.Out[A]:
        return self.operation.invoke(job, action, self.item[], *sources)


# The element type of an IterableOwned does not expose a span's origin.
# Construct the descriptor where Span still names it, then pass it to
# the same continuation as lists and explicit descriptors.
trait _SpanInput:
    def _fp_scan[I: _Invocation, N: _Node, A: _Result, *Xs: Movable & Deinitable](
        self, var operation: I, job: N, request: A, *args: *Xs,
    ) raises -> I.Out[A]: ...

    def _fp_slot[
        d: DType, i: Int, I: _Invocation, N: _Node, A: _Result, *Xs: Movable & Deinitable,
    ](self, var operation: I, job: N, action: A, *args: *Xs) raises -> I.Out[A]: ...


__extension Span(_SpanInput):
    def _fp_scan[I: _Invocation, N: _Node, A: _Result, *Xs: Movable & Deinitable](
        self, var operation: I, job: N, request: A, *args: *Xs,
    ) raises -> I.Out[A]:
        comptime S = downcast[A, _Seeded]
        comptime T = Span[S.Carry, Self.origin]
        comptime assert Self == T, "scan seed span must match the carry type"
        var action = rebind[S](request).bind[_Arguments[*Xs]](rebind[T](self))
        comptime assert I.Out[A] == I.Out[type_of(action)]
        return rebind_var[I.Out[A]](
            _Arguments[*Xs].apply[1](operation^, job, action, *args)
        )

    def _fp_slot[
        d: DType, i: Int, I: _Invocation, N: _Node, A: _Result, *Xs: Movable & Deinitable,
    ](self, var operation: I, job: N, action: A, *args: *Xs) raises -> I.Out[A]:
        comptime T = Span[Scalar[d], Self.origin]
        comptime assert Self == T, "expected a native scalar span"
        var item = source(rebind[T](self))
        return _Arguments[*Xs].apply[i+1](_Slot(operation^, Pointer(to=item)), job, action, *args)


# Natural and explicit requests construct their typed actions here. Keep
# that resolution outside both the plan and its physical consumers.
struct _Arguments[*Xs: Movable & Deinitable](_Natural):
    comptime Result[N: _Node] = _Inputs[*Self.Xs.Map[_Descriptor]()].Result[N]
    comptime Bound[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
    ] = _Scan[C, X, Y, step, reverse, o]

    @staticmethod
    def bind[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
    ](request: Scan[C, X, Y, step, reverse], seeds: Span[C, o]) -> Self.Bound[
        C, X, Y, step, reverse, o
    ]:
        return _Scan(request.copy(), seeds)

    comptime Total[P: ParallelMonoid] = _Reduce[P]
    comptime Prefixes[P: ParallelMonoid, reverse: Bool, exclusive: Bool] = _Prefix[P, reverse, exclusive]

    @staticmethod
    def total[P: ParallelMonoid](request: Reduction[P], allow_empty: Bool) -> Self.Total[P]:
        return _Reduce(request.copy(), allow_empty)

    @staticmethod
    def prefixes[P: ParallelMonoid, reverse: Bool, exclusive: Bool](
        request: Prefix[P, reverse, exclusive],
    ) -> Self.Prefixes[P, reverse, exclusive]:
        return _Prefix(request.copy())

    comptime Length = _Length
    comptime Write[N: _Node] = _Write[Self.Result[N]]
    comptime Keep[P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest] = _Select[P, F, T == Compact]
    comptime Pair[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool] = _Fork[L, R, expensive]

    @staticmethod
    def keep[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest](
        job: _Query[N, P, F], request: T,
    ) -> Self.Keep[P, F, T]:
        comptime assert T == Count or T == Compact
        return Self.Keep[P, F, T](job.predicate.copy(), job.projection.copy(), None)

    @staticmethod
    def pair[N: _Node, L: Unary & Copyable, R: Unary & Copyable, expensive: Bool](
        job: _Forked[N, L, R, expensive],
    ) -> Self.Pair[L, R, expensive]:
        return Self.Pair[L, R, expensive](job.left.copy(), job.right.copy())

    comptime Direct[N: _Node, T: _Direct]: _Result & Defaultable = (
        Self.Length if T == Count else Self.Write[N]
    )

    @staticmethod
    def apply[i: Int, I: _Invocation, N: _Node, A: _Result](
        var operation: I, job: N, action: A, *args: *Self.Xs,
    ) raises -> I.Out[A]:
        comptime if i == Self.Xs.length:
            return operation.invoke(job, action)
        else:
            comptime X = Self.Xs[i]
            comptime if conforms_to(X, ArraySource):
                ref item = rebind[downcast[X, ArraySource]](args[i])
                return Self.apply[i+1](_Slot(operation^, Pointer(to=item)), job, action, *args)
            elif conforms_to(X, _SpanInput):
                comptime d = _ScalarDType[_OwnedElement[X]]
                return rebind[downcast[X, _SpanInput]](args[i])._fp_slot[d, i](
                    operation^, job, action, *args
                )
            else:
                comptime T = _List[X]
                comptime assert X == T, "expected a scalar list, span or source descriptor"
                var item = source(rebind[T](args[i]))
                return Self.apply[i+1](_Slot(operation^, Pointer(to=item)), job, action, *args)


trait Execution(Movable, Deinitable):
    """Common synchronous interface for independent scalar array plans.

    Use this bound in generic clients. Host-only execution requires no
    device libraries. Accelerator execution requires portable stages.
    """

    comptime _Layout[A: _Action]: Copyable & Deinitable = NoneType
    comptime _Admits[N: _Node, A: _Action]: Bool = False

    def _settings(self) raises -> _Settings: ...
    def _tuning(ref self) -> ref[self] Tuning: ...

    def _size[A: _Action](self, action: A, n: Int, mut spec: _Needs) raises -> Optional[Self._Layout[A]]:
        return None

    def _launch[N: _Node, A: _Action, *Xs: ArraySource](
        mut self, job: N, action: A, args: VariadicPack[False, *Xs],
        resources: _Resources[Xs.length, Self._Layout[A]],
    ) raises -> A.Out:
        raise Error("executor has no accelerator")

    # Lists, spans and descriptors are sized. An unconstrained pack also
    # matches explicit terminals and can steal the reduction or scan call.
    def explain[J: ArrayJob, *Xs: Sized & Movable & Deinitable](
        self, job: J, *args: *Xs,
    ) raises -> Report:
        """Inspect the natural result without evaluating the job."""
        return _Inspect(Pointer(to=self)).natural(job, *args)

    def run[J: ArrayJob, *Xs: Sized & Movable & Deinitable](
        mut self, job: J, *args: *Xs,
    ) raises -> J._Default[_Arguments[*Xs]].Out:
        """Return the owned result described by the job."""
        return _Evaluate[False](Pointer(to=self)).natural(job, *args)

    def run_into[N: _Node, d: DType, *Xs: Sized & Movable & Deinitable](
        mut self, job: Plan[N], mut output: List[Scalar[d]], *args: *Xs,
    ) raises:
        """Write a dense job into an existing list, leaving its suffix intact.

        Reserve one initialized slot per result. Keep output disjoint from
        every input. A device route includes the transfer and wait.

        Parameters:
            N: Inferred plan structure.
            d: Native result dtype.
            Xs: Scalar lists, spans or source descriptors.

        Args:
            job: The dense computation.
            output: Existing mutable storage with one slot per result.
            args: Borrowed inputs in slot order.

        Raises:
            Error: Invalid bounds, insufficient space, unavailable placement
                or failure during submission or completion.
        """
        self.run_into(job, Span(output), *args)

    def run_into[N: _Node, d: DType, o: MutOrigin, *Xs: Sized & Movable & Deinitable](
        mut self, job: Plan[N], output: Span[Scalar[d], o], *args: *Xs,
    ) raises:
        """Write into a disjoint mutable span using the synchronous executor."""
        _ = _Evaluate[False](Pointer(to=self)).dispatch(job, _Into(output), *args)

    def run_into[N: _Node, P: Unary & Copyable, F: Unary & Copyable, d: DType, *Xs: Sized & Movable & Deinitable](
        mut self, job: _Query[N, P, F], mut output: List[Scalar[d]], *args: *Xs,
    ) raises -> Int:
        """Write matches in order and return the number written.

        Provide disjoint initialized space for every candidate. The suffix
        after the last match stays unchanged, even when no positions match.

        Parameters:
            N: Inferred plan structure.
            P: Membership predicate.
            F: Projection applied to matches.
            d: Native result dtype.
            Xs: Scalar lists, spans or source descriptors.

        Args:
            job: The guarded computation.
            output: Disjoint initialized storage for every candidate.
            args: Borrowed inputs in slot order.

        Returns:
            The number of positions written.

        Raises:
            Error: Invalid bounds, insufficient space, unavailable placement
                or failure during submission or completion.
        """
        return self.run_into(job, Span(output), *args)

    def run_into[
        N: _Node, P: Unary & Copyable, F: Unary & Copyable, d: DType, o: MutOrigin,
        *Xs: Sized & Movable & Deinitable,
    ](
        mut self, job: _Query[N, P, F], output: Span[Scalar[d], o], *args: *Xs,
    ) raises -> Int:
        """Write matches into disjoint initialized space for every candidate."""
        comptime assert F.Out == Scalar[d], "destination must match the projection"
        var owned = _Arguments[*Xs].keep(job, Compact())
        comptime assert type_of(owned).Y == d
        var action = owned^.to_span(rebind[Span[Scalar[type_of(owned).Y], o]](output))
        return _Evaluate[False](Pointer(to=self)).dispatch(job, action, *args)

    def calibrate[J: ArrayJob, *Xs: Sized & Movable & Deinitable](
        mut self, job: J, *args: *Xs,
    ) raises -> Report:
        """Measure eligible completed calls for the natural result."""
        return _Evaluate[True](Pointer(to=self)).natural(job, *args)

    def explain[T: _Direct, //, N: _Node, *Xs: Movable & Deinitable](
        self, job: Plan[N], request: T, *args: *Xs,
    ) raises -> Report:
        """Plan a host result with one source per slot.

        Parameters:
            T: Dense or Count.
            N: The inferred plan structure.
            Xs: Borrowed scalar lists, spans or source descriptors.

        Args:
            job: A reusable computation.
            request: The requested result.
            args: Borrowed sources in slot order.

        Returns:
            The placement decision, exclusions and candidate byte counts.

        Raises:
            Error: The job, input domain or configuration is invalid.
        """
        return _Inspect(Pointer(to=self)).direct(job, request, *args)

    def run[T: _Direct, //, N: _Node, *Xs: Movable & Deinitable](
        mut self, job: Plan[N], request: T, *args: *Xs,
    ) raises -> _Arguments[*Xs].Direct[N, T].Out:
        """Return an owned result. Reserve staging only on the device path.

        Parameters:
            T: Dense or Count.
            N: The inferred plan structure.
            Xs: Borrowed scalar lists, spans or source descriptors.

        Args:
            job: A reusable computation.
            request: The requested result.
            args: Borrowed sources in slot order.

        Returns:
            An independent host list or the validated length.

        Raises:
            Error: Validation, placement, submission or completion failed.
        """
        return _Evaluate[False](Pointer(to=self)).direct(job, request, *args)

    def calibrate[T: _Direct, //, N: _Node, *Xs: Movable & Deinitable](
        mut self, job: Plan[N], request: T, *args: *Xs,
    ) raises -> Report:
        """Measure eligible completed calls and record their warm costs locally.

        Parameters:
            T: Dense or Count.
            N: The inferred plan structure.
            Xs: Borrowed scalar lists, spans or source descriptors.

        Args:
            job: A repeatable, identifiable computation.
            request: The requested result.
            args: Borrowed sources in slot order.

        Returns:
            A fresh placement report. Empty work requires no measurement.

        Raises:
            Error: Invalid or forced placement, unidentified work or a failed call.
        """
        return _Evaluate[True](Pointer(to=self)).direct(job, request, *args)

    def calibrate[N: _Node, dtype: DType](
        mut self, job: Plan[N], request: Dense, xs: List[Scalar[dtype]],
    ) raises -> Report:
        """Calibrate a dense job on a borrowed host list."""
        return self.calibrate(job, request, source(xs))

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

    def explain[N: _Node, L: Unary & Copyable, R: Unary & Copyable, costly: Bool, *Xs: Movable & Deinitable](
        self, job: _Forked[N, L, R, costly], request: Dense, *args: *Xs,
    ) raises -> Report:
        """Plan both consumers, including shared temporary storage."""
        return _Inspect(Pointer(to=self)).natural(job, *args)

    def calibrate[N: _Node, L: Unary & Copyable, R: Unary & Copyable, costly: Bool, *Xs: Movable & Deinitable](
        mut self, job: _Forked[N, L, R, costly], request: Dense, *args: *Xs,
    ) raises -> Report:
        """Measure both branches as one completed request."""
        return _Evaluate[True](Pointer(to=self)).natural(job, *args)

    def run[N: _Node, L: Unary & Copyable, R: Unary & Copyable, costly: Bool, *Xs: Movable & Deinitable](
        mut self, job: _Forked[N, L, R, costly], request: Dense, *args: *Xs,
    ) raises -> _Arguments[*Xs].Pair[L, R, costly].Out:
        """Return two separately owned dense outputs in branch order."""
        return _Evaluate[False](Pointer(to=self)).natural(job, *args)

    def explain[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest, *Xs: Movable & Deinitable](
        self, job: _Query[N, P, F], request: T, *args: *Xs,
    ) raises -> Report:
        """Plan or evaluate a guarded count or stable projection."""
        return _Inspect(Pointer(to=self)).dispatch(job, _Arguments[*Xs].keep(job, request), *args)

    def calibrate[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest, *Xs: Movable & Deinitable](
        mut self, job: _Query[N, P, F], request: T, *args: *Xs,
    ) raises -> Report:
        """Measure a guarded count or stable projection unless its answer is known."""
        return _Evaluate[True](Pointer(to=self)).dispatch(job, _Arguments[*Xs].keep(job, request), *args)

    def run[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest, *Xs: Movable & Deinitable](
        mut self, job: _Query[N, P, F], request: T, *args: *Xs,
    ) raises -> _Arguments[*Xs].Keep[P, F, T].Out:
        """Plan or evaluate a guarded count or stable projection."""
        return _Evaluate[False](Pointer(to=self)).dispatch(job, _Arguments[*Xs].keep(job, request), *args)

    def explain[
        N: _Node, P: ParallelMonoid, *Xs: Movable & Deinitable,
    ](
        self, job: Plan[N], request: Reduction[P], *args: *Xs,
    ) raises -> Report:
        """Plan a reduction over independent input slots."""
        return _Inspect(Pointer(to=self)).dispatch(job, request._resolve[_Arguments[*Xs]](), *args)

    def calibrate[
        N: _Node, P: ParallelMonoid, *Xs: Movable & Deinitable,
    ](
        mut self, job: Plan[N], request: Reduction[P], *args: *Xs,
    ) raises -> Report:
        """Measure an ordered reduction, including its owned scalar result."""
        return _Evaluate[True](Pointer(to=self)).dispatch(job, request._resolve[_Arguments[*Xs]](), *args)

    def run[
        N: _Node, P: ParallelMonoid, *Xs: Movable & Deinitable,
    ](
        mut self, job: Plan[N], request: Reduction[P], *args: *Xs,
    ) raises -> type_of(request._resolve[_Arguments[*Xs]]()).Out:
        """Evaluate a reduction over independent input slots."""
        return _Evaluate[False](Pointer(to=self)).dispatch(job, request._resolve[_Arguments[*Xs]](), *args)

    def explain[
        N: _Node, P: ParallelMonoid, reverse: Bool, exclusive: Bool, *Xs: Movable & Deinitable,
    ](
        self, job: Plan[N], request: Prefix[P, reverse, exclusive], *args: *Xs,
    ) raises -> Report:
        """Plan a prefix over independent input slots."""
        return _Inspect(Pointer(to=self)).dispatch(job, request._resolve[_Arguments[*Xs]](), *args)

    def calibrate[
        N: _Node, P: ParallelMonoid, reverse: Bool, exclusive: Bool, *Xs: Movable & Deinitable,
    ](
        mut self, job: Plan[N], request: Prefix[P, reverse, exclusive], *args: *Xs,
    ) raises -> Report:
        """Measure a prefix with its validated row geometry."""
        return _Evaluate[True](Pointer(to=self)).dispatch(job, request._resolve[_Arguments[*Xs]](), *args)

    def run[
        N: _Node, P: ParallelMonoid, reverse: Bool, exclusive: Bool, *Xs: Movable & Deinitable,
    ](
        mut self, job: Plan[N], request: Prefix[P, reverse, exclusive], *args: *Xs,
    ) raises -> type_of(request._resolve[_Arguments[*Xs]]()).Out:
        """Evaluate a prefix over independent input slots."""
        return _Evaluate[False](Pointer(to=self)).dispatch(job, request._resolve[_Arguments[*Xs]](), *args)

    def explain[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, *Xs: Movable & Deinitable,
    ](
        self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: List[C], *args: *Xs,
    ) raises -> Report:
        """Plan a scan over independent input slots."""
        return self.explain(job, request, Span(seeds), *args)

    def calibrate[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, *Xs: Movable & Deinitable,
    ](
        mut self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: List[C], *args: *Xs,
    ) raises -> Report:
        """Validate the seeds and require an identifiable transition before timing."""
        return self.calibrate(job, request, Span(seeds), *args)

    def run[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, *Xs: Movable & Deinitable,
    ](
        mut self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: List[C], *args: *Xs,
    ) raises -> type_of(_Arguments[*Xs].bind(request, Span(seeds))).Out:
        """Evaluate a scan over independent input slots."""
        return self.run(job, request, Span(seeds), *args)

    def explain[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin, *Xs: Movable & Deinitable,
    ](
        self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: Span[C, o], *args: *Xs,
    ) raises -> Report:
        """Plan a scan over independent input slots."""
        return _Inspect(Pointer(to=self)).dispatch(job, _Arguments[*Xs].bind(request, seeds), *args)

    def calibrate[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin, *Xs: Movable & Deinitable,
    ](
        mut self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: Span[C, o], *args: *Xs,
    ) raises -> Report:
        """Validate the seeds and require an identifiable transition before timing."""
        return _Evaluate[True](Pointer(to=self)).dispatch(job, _Arguments[*Xs].bind(request, seeds), *args)

    def run[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin, *Xs: Movable & Deinitable,
    ](
        mut self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: Span[C, o], *args: *Xs,
    ) raises -> type_of(_Arguments[*Xs].bind(request, seeds)).Out:
        """Evaluate a scan over independent input slots."""
        return _Evaluate[False](Pointer(to=self)).dispatch(job, _Arguments[*Xs].bind(request, seeds), *args)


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
