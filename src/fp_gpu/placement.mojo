"""Synchronous placement with caller-owned or managed MAX buffers."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceBuffer, DeviceContext, HostBuffer
from std.math import isfinite
from std.sys.info import size_of
from std.builtin.rebind import downcast, rebind_var
from fp.arrays._expression import ArrayBinding, Expression
from fp.arrays._terminals import Count, Compact, Dense, Reduction, Prefix, Scan, _width
from fp.callables.protocols import Unary
from fp.algebra._parallel import ParallelMonoid
from fp.iteration._selection import _Guarded, _guarded
from fp.iteration._selection_plan import _SelectionPlan
from fp.iteration._view_facts import _facts
from fp._internal.levels import _MaxPositions
from _fp_gpu._rows import _batch_fits
from _fp_gpu._value_codec import _ScalarWords
from .arrays import _SelectionWorkspace
from _fp_gpu.selection import Operation
from .algebra import reduction_scratch, prefix_scratch, enqueue_scan
from .batching import Batch
from fp.arrays.indexed import Indexed, indexed
from fp.iteration._sources import _IndexedView, _SpanView
from fp.iteration._properties import _ScalarDType, _NativeScalar
from ._buffers import _Buffers, _Pair
from _fp_gpu._binding import _DeviceBinding
from fp.arrays._plan import Plan, _Node, _Query
from fp.arrays.terminals import _dense, _selection, _selection_width, _reduce, _require_reduction, run as _host_run
from fp.iteration._placement import _Backend, _Cost, _Decision, _Placement
from fp.iteration._pack_policy import _prefer_packs
from fp.iteration._packs import _pack_width, _can_pack
from ._expression import TensorExpr, TensorSelection, tensor, _fits_axis, resident as _resident
from .terminals import enqueue, _require_device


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


enum Exclusion:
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

    def waits(self) -> Bool:
        """Whether successful execution of this decision requires completion."""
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
) raises -> Report:
    var exclusion = Exclusion.eligible
    if not n:
        exclusion = .empty
    elif not accelerator:
        exclusion = .context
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
    if costs:
        ref rate = costs.value()
        rate._validate()
        scalar_cost = rate.scalar * Float64(n)
        simd_cost = rate.simd * Float64(n)
        prefer = rate.simd < rate.scalar
        var local = simd_cost.value() if options.simd and prefer else scalar_cost.value()
        cpu = _Cost(0, 0, local, 0, 0)
        gpu = _Cost(rate.upload * Float64(upload), rate.submit, rate.device * Float64(n),
                    rate.wait, rate.download * Float64(download))
        device_cost = gpu.value().total(1)
    var decision = options.decide(prefer, cpu_cost=cpu, device_cost=gpu, force=force)
    return Report(decision^, .eligible, Exclusion.eligible if packs else Exclusion.layout,
                  exclusion, n, upload, download, scratch, resident,
                  scalar_cost^, simd_cost^, device_cost^, None)


def _describe_dense[V: _IndexedView, //, result: DType](
    view: V, ctx: DeviceContext, *, storage: Bool, limit: Int, upload: Int,
    resident: Bool, allow_transfer: Bool, allow_wait: Bool,
    costs: Optional[DenseCosts], force: Optional[_Backend],
) raises -> Report:
    comptime assert V.Element == Scalar[result]
    var spec = _Write[result]().needs(view)
    var n = len(view)
    return _describe(
        n, packs=spec.packs, prefer=spec.prefer,
        accelerator=ctx.api() != "cpu", storage=storage, limit=limit,
        upload=upload, download=spec.download, resident=resident,
        allow_transfer=allow_transfer, allow_wait=allow_wait, costs=costs, force=force,
    )


def explain[N: _Node, dtype: DType, result: DType](
    ctx: DeviceContext, job: Plan[N], request: Dense,
    source: HostBuffer[dtype], output: HostBuffer[result],
    staged: DeviceBuffer[dtype], destination: DeviceBuffer[result],
    *, allow_transfer: Bool = False, allow_wait: Bool = False, resident: Bool = False,
    costs: Optional[DenseCosts] = None, force: Optional[_Backend] = None,
) raises -> Report:
    """Inspect a dense request without allocating buffers or submitting work."""
    var host = job.bind(indexed(source.as_span()))
    if len(output) != len(host):
        raise Error("automatic execution needs exactly one slot per result")
    comptime V = downcast[type_of(host).B._Source, _IndexedView]
    comptime assert type_of(host).B == Indexed[V]
    return _describe_dense[result](
        rebind[Indexed[V]](host._binding)._view, ctx,
        storage=len(staged) == len(source) and len(destination) == len(host),
        limit=max(len(source), job._node._index_limit()),
        upload=0 if resident else len(source) * size_of[Scalar[dtype]](),
        resident=resident, allow_transfer=allow_transfer, allow_wait=allow_wait,
        costs=costs, force=force,
    )


def execute[N: _Node, dtype: DType, result: DType](
    ctx: DeviceContext, job: Plan[N], request: Dense,
    source: HostBuffer[dtype], mut output: HostBuffer[result],
    mut staged: DeviceBuffer[dtype], mut destination: DeviceBuffer[result],
    *, allow_transfer: Bool = False, allow_wait: Bool = False, resident: Bool = False,
    costs: Optional[DenseCosts] = None, force: Optional[_Backend] = None,
) raises -> _Decision:
    """Execute a portable single-input job and return the placement decision.

    Supply disjoint caller-owned buffers. The host input must be current.
    Set resident only if staged already holds its identical contents.
    Both transfers and a wait must be authorized for a device result.
    Device buffers must match the respective host lengths for whole copies.
    Keep all buffers alive and unchanged after a submission error until the
    stream is known to be quiescent. No failed submission is replayed.
    """
    var report = explain(ctx, job, request, source, output, staged, destination,
                         allow_transfer=allow_transfer, allow_wait=allow_wait, resident=resident,
                         costs=costs, force=force)
    var decision = report._require()
    if decision.backend == .device:
        var src = TileTensor(staged, row_major(len(source))).as_imm()
        var candidate = job.bind(tensor(src))
        comptime B = downcast[type_of(candidate).B._Source, _DeviceBinding]
        comptime assert type_of(candidate).B == TensorExpr[B]
        ref bound = rebind[Expression[TensorExpr[B]]](candidate)
        if not resident:
            ctx.enqueue_copy(staged, source)
        enqueue(ctx, bound, request, TileTensor(destination, row_major(report.length)))
        ctx.enqueue_copy(output, destination)
        ctx.synchronize()
    else:
        var host = job.bind(indexed(source.as_span()))
        _write_host(host, output.as_span(), decision.backend)
    return decision^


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
    def _device(self, mut store: _Buffers, i: Int) raises -> DeviceBuffer[Self.D]: ...


@fieldwise_init
struct _Operand[dtype: DType, o: ImmOrigin](_Source):
    comptime Host = Indexed[_SpanView[Scalar[Self.dtype], Self.o]]
    comptime D = Self.dtype
    var data: Span[Scalar[Self.dtype], Self.o]
    var mirror: Optional[DeviceBuffer[Self.dtype]]

    def __len__(self) -> Int:
        return len(self.data)

    def _host(self) -> Self.Host:
        return indexed(self.data)

    def _resident(self) -> Bool:
        return Bool(self.mirror)

    def _device(self, mut store: _Buffers, i: Int) raises -> DeviceBuffer[Self.D]:
        if self.mirror:
            return self.mirror.value().copy()
        return store.upload(i, self.data)


def source[dtype: DType](xs: List[Scalar[dtype]]) -> _Operand[dtype, origin_of(xs[0])]:
    """Borrow a host list as one slot in a heterogeneous job."""
    return _Operand(Span(xs), Optional[DeviceBuffer[dtype]]())


def source[dtype: DType](
    xs: List[Scalar[dtype]], mirror: DeviceBuffer[dtype],
) raises -> _Operand[dtype, origin_of(xs[0])]:
    """Borrow host data with an identical, up-to-date copy on this stream."""
    if len(xs) != len(mirror):
        raise Error("device mirror must match host length")
    return _Operand(Span(xs), Optional(mirror.copy()))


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


trait _Action(Movable, Deinitable):
    comptime Out: Movable & Deinitable

    def needs[V: _IndexedView](self, view: V) raises -> _Needs: ...

    def known(self, n: Int) raises -> Self.Out:
        raise Error("expected a selection proof")

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out: ...

    def device[B: _DeviceBinding](
        self, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
    ) raises -> Self.Out: ...


@fieldwise_init
struct _Write[dtype: DType](_Action):
    comptime Out = List[Scalar[Self.dtype]]

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        return _needs[Self.dtype, _pack_width[V, Self.dtype]()](view, len(view) * size_of[Scalar[Self.dtype]]())

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        var out = Self.Out(length=len(job), fill=0)
        _write_host(job, Span(out), backend)
        return out^

    def device[B: _DeviceBinding](
        self, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
    ) raises -> Self.Out:
        var output = store.device[Self.dtype](i, len(job))
        enqueue(store.ctx, job, Dense(), TileTensor(output, row_major(len(job))))
        return store.read(i, output)


@fieldwise_init
struct _Select[P: Unary & Copyable, F: Unary & Copyable, compact: Bool](_Action):
    comptime Rule = _Guarded[Self.P, Self.F]
    comptime D = Self.Rule.Input
    comptime Y = Self.Rule.Output
    comptime Out = List[Scalar[Self.Y]] if Self.compact else Int
    comptime Work = _SelectionWorkspace[
        Operation.compact if Self.compact else Operation.count, Self.D, Self.Y if Self.compact else Self.D,
    ]
    var pred: Self.P
    var project: Self.F

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        comptime w = _selection_width[V, Self.Rule, Self.compact]()
        var n = len(view)
        var fits = n <= _MaxPositions
        var scratch = Self.Work.requirements(n).scratch if fits and n else 0
        var bytes = 8 + (n * size_of[Scalar[Self.Y]]() if Self.compact else 0)
        var spec = _needs[Self.D, w, Self.Y if Self.compact else Self.D](view, bytes, 8 * scratch, fits)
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

    def device[B: _DeviceBinding](
        self, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
    ) raises -> Self.Out:
        var n = len(job)
        var spec = Self.Work.requirements(n)
        var scratch = store.device[.int64](i, spec.scratch)
        var answer = store.device[.int64](i+1, spec.answer)
        var output: Self.Work._Storage.Vector
        comptime if Self.compact:
            output = rebind_var[Self.Work._Storage.Vector](store.device[Self.Y](i+2, spec.output))
        else:
            output = rebind_var[Self.Work._Storage.Vector](None)
        var work = Self.Work(Self.Work._Storage(n, scratch^, answer^, output^))
        var q = job^.select(self.pred.copy(), self.project.copy())
        comptime if Self.compact:
            enqueue(store.ctx, q, Compact(), work)
        else:
            enqueue(store.ctx, q, Count(), work)
        var hits = Int(store.read(i+1, work.count())[0])
        comptime if Self.compact:
            var values = List[Scalar[Self.Y]](length=hits, fill=0)
            if hits:
                var prefix = work.output().create_sub_buffer[Self.Y](0, hits)
                store.download(i+2, prefix, Span(values))
            return rebind_var[Self.Out](values^)
        else:
            return rebind_var[Self.Out](hits)


@fieldwise_init
struct _Reduce[P: ParallelMonoid](_Action):
    comptime Out = Self.P.Algebra.Value
    comptime D = _ScalarDType[Self.Out]
    comptime Word = _ScalarWords[Self.D]
    var request: Reduction[Self.P]

    def needs[V: _IndexedView](self, view: V) raises -> _Needs:
        _require_reduction(len(view))
        var fits = len(view) <= _MaxPositions
        var slots = reduction_scratch[Self.Word](len(view)) if fits else 0
        comptime size = size_of[Self.Out]()
        return _needs[Self.D, _pack_width[V, Self.D]()](view, size, slots * size, fits)

    def host[V: _IndexedView](
        self, var job: Expression[Indexed[V]], backend: _Backend,
    ) raises -> Self.Out:
        comptime assert V.Element == Self.Out
        return _reduce(job, self.request, backend)

    def device[B: _DeviceBinding](
        self, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
    ) raises -> Self.Out:
        comptime assert Self.Out == Scalar[Self.D]
        var scratch = store.device[Self.D](i, reduction_scratch[Self.Word](len(job)))
        var answer = store.device[Self.D](i+1, 1)
        enqueue[Self.Word](store.ctx, job, self.request, scratch, answer)
        var value = store.read(i+1, answer)[0]
        return rebind_var[Self.Out](value)


def _rows[C: DType, Y: DType, scan: Bool](
    n: Int, rows: Int,
) raises -> _Needs:
    var width = _width(n, rows)
    var fits = _batch_fits(width, rows)
    var scratch = 0
    var finals = rows * size_of[Scalar[C]]()
    comptime if not scan:
        if fits:
            scratch = prefix_scratch[_ScalarWords[C]](Batch(rows, width)) * size_of[Scalar[C]]()
    return _Needs(False, False, fits, finals if scan else 0,
                  finals + n * size_of[Scalar[Y]](), scratch, None)


@fieldwise_init
struct _Prefix[P: ParallelMonoid, reverse: Bool, exclusive: Bool](_Action):
    comptime D = _ScalarDType[Self.P.Algebra.Value]
    comptime Word = _ScalarWords[Self.D]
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

    def device[B: _DeviceBinding](
        self, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
    ) raises -> Self.Out:
        var rows = self.request.rows
        var shape = Batch(rows, _width(len(job), rows))
        var scratch = store.device[Self.D](i, prefix_scratch[Self.Word](shape))
        var finals = store.device[Self.D](i+1, rows)
        var output = store.device[Self.D](i+2, len(job))
        enqueue[Self.Word](store.ctx, job, self.request, scratch, finals, output)
        return (store.read(i+1, finals), store.read(i+2, output))


@fieldwise_init
struct _Scan[
    C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
    step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
](_Action):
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

    @staticmethod
    def _advance[B: _DeviceBinding](
        var carry: Scalar[Self.c], var x: B.View.Element,
    ) -> Tuple[Scalar[Self.c], Scalar[Self.y]]:
        # A native step's exact signature is part of its type. Adapt the
        # scalar codec aliases only after checking all three equalities.
        comptime assert B.View.Element == Self.X and _NativeScalar[Self.C] and _NativeScalar[Self.Y]
        var next = Self.step(rebind_var[Self.C](carry), rebind_var[Self.X](x^))
        return rebind_var[Tuple[Scalar[Self.c], Scalar[Self.y]]](next^)

    def device[B: _DeviceBinding](
        self, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
    ) raises -> Self.Out:
        comptime assert B.View.Element == Self.X and _NativeScalar[Self.C] and _NativeScalar[Self.Y]
        var seeds = store.upload(i, rebind[Span[Scalar[Self.c], Self.o]](self.seeds))
        var finals = store.device[Self.c](i+1, len(seeds))
        var output = store.device[Self.y](i+2, len(job))
        var starts = _resident(seeds)
        var shape = Batch(len(seeds), _width(len(job), len(seeds)))
        enqueue_scan[_ScalarWords[Self.c], _ScalarWords[Self.y], Self._advance[B], Self.reverse](
            store.ctx, job._binding, starts, shape,
            TileTensor(finals, row_major(len(seeds))), TileTensor(output, row_major(len(job))),
        )
        return rebind_var[Self.Out]((store.read(i+1, finals), store.read(i+2, output)))


def _known(ex: Executor, length: Int, n: Int, resident: Bool) raises -> Report:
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
    def inspect[N: _Node, A: _Action](
        ex: Executor, job: N, action: A, args: VariadicPack[False, *Self.Xs],
    ) raises -> Report:
        ex._store._ready()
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
                    upload += len(args[i]) * size_of[Scalar[Self.Xs[i].D]]()
        comptime V = downcast[Self.Binding[N]._Source, _IndexedView]
        comptime assert Self.Binding[N] == Indexed[V]
        var spec = action.needs(rebind[Indexed[V]](host._binding)._view)
        if spec.known and (not ex.force or ex.force.value() == .scalar):
            return _known(ex, len(host), spec.known.value(), resident)
        return _describe(
            len(host), packs=spec.packs, prefer=spec.prefer, accelerator=ex._store.ctx.api() != "cpu",
            storage=spec.fits, limit=limit, upload=upload + spec.upload, download=spec.download,
            scratch=spec.scratch, resident=resident, allow_transfer=True, allow_wait=True,
            costs=ex.costs, force=ex.force,
        )

    @staticmethod
    def run[N: _Node, A: _Action](
        mut ex: Executor, job: N, action: A, args: VariadicPack[False, *Self.Xs],
    ) raises -> A.Out:
        var info = Self.inspect(ex, job, action, args)
        var choice = info._require()
        if info.known_count:
            return action.known(info.known_count.value())
        if choice.backend == .device:
            return Self.device(ex._store, job, action, args, 0)
        comptime V = downcast[Self.Binding[N]._Source, _IndexedView]
        comptime assert Self.Binding[N] == Indexed[V]
        var host = Self.host(job, args)
        return action.host(rebind_var[Expression[Indexed[V]]](host^), choice.backend)

    @staticmethod
    def device[N: _Node, A: _Action, *Bs: ArrayBinding & Copyable](
        mut store: _Buffers, job: N, action: A, args: VariadicPack[False, *Self.Xs],
        used: Int, *bound: *Bs,
    ) raises -> A.Out:
        comptime i = Bs.length
        comptime if i == Self.Xs.length:
            var candidate = job._bind[*Bs](bound)
            comptime B = downcast[type_of(candidate).B._Source, _DeviceBinding]
            comptime assert type_of(candidate).B == TensorExpr[B]
            return action.device(store, rebind_var[Expression[TensorExpr[B]]](candidate^), used)
        elif N.Uses[i]:
            var buf = args[i]._device(store, used)
            var desc = _resident(buf)
            return Self.device(store, job, action, args, used + Int(not args[i]._resident()), *bound, desc)
        else:
            return Self.device(store, job, action, args, used, *bound, args[i]._host())


struct Executor(Movable):
    """Run portable array jobs with reusable staging on one MAX stream.

    A synchronous run authorizes transfers and a completion wait on a
    selected GPU path. It returns a fresh host list. Hold the executor
    through a successful finish if a device operation raises.
    """
    var _store: _Buffers
    var costs: Optional[DenseCosts]
    var force: Optional[_Backend]

    def __init__(
        out self, ctx: DeviceContext[], *, var costs: Optional[DenseCosts] = None,
        var force: Optional[_Backend] = None,
    ):
        self._store = _Buffers(ctx.copy(), List[_Pair](), False, False, List[_Pair](), List[DeviceBuffer[.uint8]]())
        self.costs = costs^
        self.force = force^

    def finish(mut self) raises:
        """Confirm completion before reuse after a failed submission."""
        self._store.finish()


    def explain[N: _Node, *Xs: _Source](
        self, job: Plan[N], request: Dense, *args: *Xs,
    ) raises -> Report:
        """Plan a host result with one source per slot."""
        return _Inputs[*Xs].inspect(self, job._node, _Write[_Inputs[*Xs].Result[N]](), args)

    def run[N: _Node, *Xs: _Source](
        mut self, job: Plan[N], request: Dense, *args: *Xs,
    ) raises -> List[Scalar[_Inputs[*Xs].Result[N]]]:
        """Return an owned result. Reserve staging only on the device path."""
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

    def explain[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: Copyable & Deinitable, *Xs: _Source](
        self, job: _Query[N, P, F], request: T, *args: *Xs,
    ) raises -> Report where T == Count or T == Compact:
        """Plan or evaluate a guarded count or stable projection."""
        var action = _Select[P, F, T == Compact](job.predicate.copy(), job.projection.copy())
        return _Inputs[*Xs].inspect(self, job.parent, action, args)

    def run[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: Copyable & Deinitable, *Xs: _Source](
        mut self, job: _Query[N, P, F], request: T, *args: *Xs,
    ) raises -> _Select[P, F, T == Compact].Out where T == Count or T == Compact:
        """Plan or evaluate a guarded count or stable projection."""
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
        self._store._ready()
        var n = len(_Inputs[*Xs].host(job._node, args))
        return _known(self, n, n, False)

    def run[N: _Node, *Xs: _Source](
        mut self, job: Plan[N], request: Count, *args: *Xs,
    ) raises -> Int:
        """Return the length of a dense plan without running its stages."""
        var info = self.explain(job, request, *args)
        _ = info._require()
        return info.length

    def _begin(mut self) raises:
        if self._store.pending and not self._store.chaining:
            raise Error("confirm completion before further submissions")
        _require_device(self._store.ctx)
        if self.force and self.force.value() != .device:
            raise Error("queued results require the device backend")
        # Until the complete enqueue succeeds, only finish is permitted.
        self._store.pending = True
        self._store.chaining = False

    def upload[dtype: DType](mut self, xs: List[Scalar[dtype]]) raises -> DeviceBuffer[dtype]:
        """Queue one snapshot. The returned native buffer survives finish."""
        self._begin()
        var input = self._store.upload(len(self._store.slots), Span(xs))
        # This pair escapes the staging pool. A later run must never
        # overwrite a buffer kept by the caller after synchronization.
        self._store.uploads.append(self._store.slots.pop())
        self._store.chaining = True
        return input^

    def submit[N: _Node, *Bs: ArrayBinding & Copyable](
        mut self, job: Plan[N], request: Dense, *args: *Bs,
    ) raises -> DeviceBuffer[_ScalarDType[N.Bound[*Bs].Element]]:
        """Queue a dense producer on resident tensor slots without a wait."""
        var bound = job.bind(*args)
        comptime B = downcast[N.Bound[*Bs]._Source, _DeviceBinding]
        comptime assert N.Bound[*Bs] == TensorExpr[B]
        comptime dtype = _ScalarDType[N.Bound[*Bs].Element]
        self._begin()
        var output = self._store.ctx.enqueue_create_buffer[dtype](len(bound))
        self._store.keep(output)
        enqueue(self._store.ctx, rebind[Expression[TensorExpr[B]]](bound), request,
                TileTensor(output, row_major(len(bound))))
        self._store.chaining = True
        return output^

    def submit[
        N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: Copyable & Deinitable,
        *Bs: ArrayBinding & Copyable,
    ](
        mut self, job: _Query[N, P, F], request: T, *args: *Bs,
    ) raises -> _Select[P, F, T == Compact].Work where T == Count or T == Compact:
        """Queue a guarded terminal. Keep the count and valid prefix on device."""
        var selected = job.bind(*args)
        comptime B = downcast[N.Bound[*Bs]._Source, _DeviceBinding]
        comptime assert N.Bound[*Bs] == TensorExpr[B]
        ref query = rebind[TensorSelection[B, P, F]](selected)
        self._begin()
        var work = _Select[P, F, T == Compact].Work.allocate(self._store.ctx, max(1, len(query._source)))
        self._store.keep(work.count())
        self._store.keep(work._storage.scratch)
        comptime if T == Compact:
            self._store.keep(work.output())
        enqueue(self._store.ctx, query, request, work)
        self._store.chaining = True
        return work^

    def read[dtype: DType](mut self, result: DeviceBuffer[dtype]) raises -> List[Scalar[dtype]]:
        """Copy exactly this native buffer to an owned list and finish the stream."""
        self._begin()
        self._store._reserve(0, len(result) * size_of[Scalar[dtype]]())
        return self._store.read(0, result)
