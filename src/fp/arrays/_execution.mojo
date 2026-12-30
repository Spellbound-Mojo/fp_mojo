"""One synchronous array contract and its native scalar and SIMD implementations."""

from std.collections import Array
from std.math import isfinite
from std.sys.info import size_of
from std.builtin.rebind import downcast, rebind_var
from fp.callables.protocols import Unary
from fp.algebra._parallel import ParallelMonoid
from fp.iteration._views import _Stride
from fp.iteration._sources import _IndexedView, _SpanView
from fp.iteration._properties import _ScalarDType
from fp.iteration._placement import _Backend, _Cost, _Decision, _Estimates, _Exclusion, _Placement
from fp.iteration._packs import _can_pack
from ._calibration import _EstimateSource, _Identity, _Dimensions, _Workload, _Bracket, _Evidence, _blend
from ._expression import ArrayBinding, Expression
from ._plan import Plan, _Node, _Query, _fits_axis, _Interval, _Forked
from ._terminals import Count, Compact, Dense, Reduction, Prefix, Scan
from .indexed import Indexed, indexed
from ._staging import _Stager
from ._actions import _Action, _Needs, _Write, _Fork, _Select, _Prefix, _action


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
    var key: _Workload
    var rates: DenseCosts
    var compilation: Float64
    var scratch: Float64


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
    var _samples: List[_Sample]

    def __init__(out self):
        self.interpolate = False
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
        if not report._evidence or not report._evidence.value().recordable:
            raise Error("calibration requires an identifiable managed workload")
        rates._validate()
        if compilation < 0 or scratch < 0 or not isfinite(compilation) or not isfinite(scratch):
            raise Error("expected finite nonnegative preparation costs")
        var sample = _Sample(report._evidence.value().key.copy(), rates.copy(), compilation, scratch)
        var found = self._find(sample.key)
        if found:
            self._samples[found.value()] = sample^
        else:
            self._samples.append(sample^)

    def _find(self, key: _Workload) -> Optional[Int]:
        for i in range(len(self._samples)):
            if self._samples[i].key.matches(key):
                return Optional(i)
        return None

    def _estimate(self, mut evidence: _Evidence, mut costs: Optional[DenseCosts]) -> Float64:
        ref key = evidence.key
        var found = self._find(key)
        var compilation: Float64
        var scratch: Float64
        if found:
            ref sample = self._samples[found.value()]
            costs = sample.rates.copy()
            compilation = sample.compilation
            scratch = sample.scratch
        elif self.interpolate and key.stride > 0:
            var bounds = _Bracket()
            for i in range(len(self._samples)):
                bounds.consider(key, self._samples[i].key, i)
            if not bounds.lower or not bounds.upper:
                return 0
            ref a = self._samples[bounds.lower.value()]
            ref b = self._samples[bounds.upper.value()]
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

    def _require(self) raises -> _Decision:
        if self.decision.backend == .unavailable:
            raise Error("requested execution is unavailable")
        return self.decision.copy()


def _describe(
    n: Int, *, packs: Bool, prefer: Bool, accelerator: Bool, storage: Bool,
    limit: Int, upload: Int, download: Int, resident: Bool, scratch: Int = 0,
    allow_transfer: Bool, allow_wait: Bool,
    costs: Optional[DenseCosts], force: Optional[_Backend],
    preparation: Float64 = 0, calibrated: Bool = False, encodable: Bool = True,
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
    var decision = options.decide(estimates, force=force)
    return Report(decision^, .eligible, Exclusion.eligible if options.simd else Exclusion.layout,
                  options.device_exclusion, n, upload, download, scratch, resident,
                  estimates.scalar.copy(), estimates.simd.copy(), estimates.device.copy(),
                  None, calibrated, preparation, movement, None)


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


struct _Resources[slots: Int, Layout: Copyable & Deinitable](Movable):
    """Per-call storage facts. The backend owns the native terminal layout."""
    var domain: _Stride
    var areas: Array[_Interval, Self.slots]
    var layout: Optional[Self.Layout]

    def __init__(out self, length: Int):
        self.domain = _Stride(0, length, 1)
        self.areas = Array[_Interval, Self.slots](fill=_Interval(0, 0))
        self.layout = None


struct _Inputs[*Xs: _Source]:
    comptime Binding[N: _Node] = N.Bound[*Self.Xs.Map[_Host]()]
    comptime Result[N: _Node] = _ScalarDType[Self.Binding[N].Element]
    # Dense output type depends on all input bindings, including their origins.
    comptime Write[N: _Node] = _Write[Self.Result[N]]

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
    ) raises -> Tuple[Report, Expression[Self.Binding[N]], _Resources[Self.Xs.length, E._Layout[A]]]:
        # A host execution consumes exactly the binding used to validate
        # the domain and inspect demand. Its origins still belong to args.
        var policy = ex._settings()
        var host = Self.host(job, args)
        var resources = _Resources[Self.Xs.length, E._Layout[A]](len(host))
        var limit = job._index_limit()
        var upload = 0
        var resident = False
        var stride = 0
        var source_type = Self.Result[N]
        comptime for i in range(Self.Xs.length):
            comptime if N.Uses[i]:
                limit = max(limit, len(args[i]))
                var area = job._demand[i](resources.domain)
                comptime if N.SingleInput:
                    source_type = Self.Xs[i].D
                    # A single input chain is affine after validated slice
                    # composition. A merged interval cannot prove a stride.
                    if len(host) > 1:
                        stride = (len(area) - 1) // (len(host) - 1)
                if args[i]._resident():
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
        var key = _Workload(identity^, size.copy(), source_type,
                            stride if spec.width == len(host) else 0, resident, spec.packs, spec.hits.copy())
        var evidence = _Evidence(key^, identifiable, None)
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
            preparation=preparation, calibrated=calibrated, encodable=E._Admits[N, A],
        )
        info._evidence = evidence^
        return (info^, host^, resources^)

    @staticmethod
    def run[E: Execution, N: _Node, A: _Action](
        mut ex: E, job: N, action: A, args: VariadicPack[False, *Self.Xs],
    ) raises -> A.Out:
        var (info, host, resources) = Self._prepare(ex, job, action, args)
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

    def _launch[N: _Node, A: _Action, *Xs: _Source](
        mut self, job: N, action: A, args: VariadicPack[False, *Xs],
        resources: _Resources[Xs.length, Self._Layout[A]],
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
        comptime Inputs = _Inputs[*Xs]
        return Inputs.inspect(self, job._node, Inputs.Write[N](), args)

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
        return Inputs.run(self, job._node, Inputs.Write[N](), args)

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
        return _Inputs[*Xs].inspect(self, job.parent, _action(job, request), args)

    def run[N: _Node, L: Unary & Copyable, R: Unary & Copyable, costly: Bool, *Xs: _Source](
        mut self, job: _Forked[N, L, R, costly], request: Dense, *args: *Xs,
    ) raises -> _Fork[L, R, costly].Out:
        """Return two separately owned dense outputs in branch order."""
        return _Inputs[*Xs].run(self, job.parent, _action(job, request), args)

    def explain[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: Copyable & Deinitable, *Xs: _Source](
        self, job: _Query[N, P, F], request: T, *args: *Xs,
    ) raises -> Report:
        """Plan or evaluate a guarded count or stable projection."""
        return _Inputs[*Xs].inspect(self, job.parent, _action(job, request), args)

    def run[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: Copyable & Deinitable, *Xs: _Source](
        mut self, job: _Query[N, P, F], request: T, *args: *Xs,
    ) raises -> _Select[P, F, T == Compact].Out:
        """Plan or evaluate a guarded count or stable projection."""
        return _Inputs[*Xs].run(self, job.parent, _action(job, request), args)

    def explain[
        N: _Node, P: ParallelMonoid, *Xs: _Source,
    ](
        self, job: Plan[N], request: Reduction[P], *args: *Xs,
    ) raises -> Report:
        """Plan a reduction over independent input slots."""
        return _Inputs[*Xs].inspect(self, job._node, _action(request), args)

    def run[
        N: _Node, P: ParallelMonoid, *Xs: _Source,
    ](
        mut self, job: Plan[N], request: Reduction[P], *args: *Xs,
    ) raises -> P.Algebra.Value:
        """Evaluate a reduction over independent input slots."""
        return _Inputs[*Xs].run(self, job._node, _action(request), args)

    def explain[
        N: _Node, P: ParallelMonoid, reverse: Bool, exclusive: Bool, *Xs: _Source,
    ](
        self, job: Plan[N], request: Prefix[P, reverse, exclusive], *args: *Xs,
    ) raises -> Report:
        """Plan a prefix over independent input slots."""
        return _Inputs[*Xs].inspect(self, job._node, _action(request), args)

    def run[
        N: _Node, P: ParallelMonoid, reverse: Bool, exclusive: Bool, *Xs: _Source,
    ](
        mut self, job: Plan[N], request: Prefix[P, reverse, exclusive], *args: *Xs,
    ) raises -> _Prefix[P, reverse, exclusive].Out:
        """Evaluate a prefix over independent input slots."""
        return _Inputs[*Xs].run(self, job._node, _action(request), args)

    def explain[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, *Xs: _Source,
    ](
        self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: List[C], *args: *Xs,
    ) raises -> Report:
        """Plan a scan over independent input slots."""
        return _Inputs[*Xs].inspect(self, job._node, _action(request, seeds), args)

    def run[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, *Xs: _Source,
    ](
        mut self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: List[C], *args: *Xs,
    ) raises -> Tuple[List[C], List[Y]]:
        """Evaluate a scan over independent input slots."""
        return _Inputs[*Xs].run(self, job._node, _action(request, seeds), args)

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
