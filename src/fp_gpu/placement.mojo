"""MAX-specific requirements and submissions for the shared array executor."""

from std.collections import Array
from layout import TileTensor, row_major
from max.gpu.host import DeviceBuffer, DeviceContext, HostBuffer
from std.sys.info import size_of
from std.builtin.rebind import downcast, rebind_var
from fp.arrays._expression import ArrayBinding, Expression
from fp.arrays._terminals import Count, Compact, Dense, _width
from fp.arrays._execution import (
    DenseCosts, Tuning, Report, Exclusion, _describe, _write_host, _Source, _Operand,
    _Action, _Needs, _Targets, _Write, _Fork, _Select, _Reduce, _Prefix, _Scan, Execution, _Settings,
)
from fp.callables.protocols import Unary
from fp.algebra._parallel import ParallelMonoid
from fp._internal.levels import _MaxPositions
from _fp_gpu._rows import _batch_fits
from _fp_gpu._value_codec import _ScalarWords
from .arrays import _SelectionWorkspace
from _fp_gpu.selection import Operation
from .algebra import reduction_scratch, prefix_scratch, enqueue_scan
from .batching import Batch
from fp.arrays.indexed import Indexed, indexed
from fp.iteration._views import _Stride
from fp.iteration._sources import _IndexedView
from fp.iteration._properties import _ScalarDType, _NativeScalar
from ._buffers import _Buffers, _Pair, _Traffic
from _fp_gpu._binding import _DeviceBinding
from fp.arrays._plan import Plan, _Node, _Query, _Captures
from fp.iteration._placement import _Backend, _Decision
from ._expression import TensorExpr, TensorSelection, tensor, resident as _resident, _can_encode
from .terminals import enqueue, _require_device


def _describe_dense[N: _Node, B: ArrayBinding, dtype: DType, result: DType](
    ctx: DeviceContext, job: Plan[N], host: Expression[B], source: HostBuffer[dtype],
    output: HostBuffer[result], staged: Int, destination: Int,
    allow_transfer: Bool, allow_wait: Bool, resident: Bool,
    costs: Optional[DenseCosts], force: Optional[_Backend],
) raises -> Report:
    var length = len(source)
    if len(output) != len(host):
        raise Error("automatic execution needs exactly one slot per result")
    comptime V = downcast[B._Source, _IndexedView]
    comptime assert B == Indexed[V] and V.Element == Scalar[result]
    var spec = _Write[result]().needs(rebind[Indexed[V]](host._binding)._view)
    return _describe(
        len(host), packs=spec.packs, prefer=spec.prefer,
        accelerator=ctx.api() != "cpu", encodable=N.Accepts[_MAX],
        storage=staged == length and destination == len(host),
        limit=max(length, job._node._index_limit()),
        upload=0 if resident else length * size_of[Scalar[dtype]](),
        download=spec.download, resident=resident, allow_transfer=allow_transfer,
        allow_wait=allow_wait, costs=costs, force=force,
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
    return _describe_dense(
        ctx, job, host, source, output, len(staged), len(destination),
        allow_transfer, allow_wait, resident, costs, force,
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
    var host = job.bind(indexed(source.as_span()))
    var report = _describe_dense(
        ctx, job, host, source, output, len(staged), len(destination),
        allow_transfer, allow_wait, resident, costs, force,
    )
    var decision = report._require()
    comptime if N.Accepts[_MAX]:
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
            return decision^
    _write_host(host, output.as_span(), decision.backend)
    return decision^


def source[dtype: DType](xs: List[Scalar[dtype]]) -> _Operand[dtype, origin_of(xs[0]), DeviceBuffer[dtype]]:
    """Borrow one ordinary host slot."""
    return _Operand(Span(xs), Optional[DeviceBuffer[dtype]]())


def source[dtype: DType](
    xs: List[Scalar[dtype]], mirror: DeviceBuffer[dtype],
) raises -> _Operand[dtype, origin_of(xs[0]), DeviceBuffer[dtype]]:
    """Borrow host data with an identical, up-to-date copy on this stream."""
    if len(xs) != len(mirror):
        raise Error("device mirror must match host length")
    return _Operand(Span(xs), Optional(mirror.copy()))


trait _Terminal:
    comptime Encodable: Bool = True
    comptime Action: _Action

    @staticmethod
    def size(action: Self.Action, n: Int, mut spec: _Needs) raises:
        pass

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
    ) raises -> Self.Action.Out: ...


struct _GPUWrite[dtype: DType](_Terminal):
    comptime Action = _Write[Self.dtype]

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
    ) raises -> Self.Action.Out:
        var output = store.device[Self.dtype](i, len(job))
        enqueue(store.ctx, job, Dense(), TileTensor(output, row_major(len(job))))
        return store.read(i, output)


struct _GPUFork[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool](_Terminal):
    comptime Encodable = _can_encode[Self.L]() and _can_encode[Self.R]()
    comptime Action = _Fork[Self.L, Self.R, Self.expensive]

    @staticmethod
    def _outputs[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, binding: TensorExpr[B], i: Int,
    ) raises -> Self.Action.Out:
        var a = store.device[Self.Action.A](i, len(binding))
        var b = store.device[Self.Action.B](i+1, len(binding))
        enqueue(store.ctx, Expression(binding.copy()).map(action.left.copy()), Dense(),
                TileTensor(a, row_major(len(binding))))
        enqueue(store.ctx, Expression(binding.copy()).map(action.right.copy()), Dense(),
                TileTensor(b, row_major(len(binding))))
        return store.read_pair(i, a, b)

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
    ) raises -> Self.Action.Out:
        comptime if Self.Action.Policy.Store:
            var temp = store.device[Self.Action.D](i, len(job))
            var ready = job^.into_binding().prepare[2, Self.expensive](
                store.ctx, TileTensor(temp, row_major(len(temp))),
            )
            return Self._outputs(action, store, ready, i+1)
        else:
            return Self._outputs(action, store, job._binding, i)


struct _GPUSelect[P: Unary & Copyable, F: Unary & Copyable, compact: Bool](_Terminal):
    comptime Encodable = _can_encode[Self.P]() and _can_encode[Self.F]()
    comptime Action = _Select[Self.P, Self.F, Self.compact]
    comptime D = Self.Action.D
    comptime Y = Self.Action.Y
    comptime Work = _SelectionWorkspace[
        Operation.compact if Self.compact else Operation.count, Self.D, Self.Y if Self.compact else Self.D,
    ]

    @staticmethod
    def size(action: Self.Action, n: Int, mut spec: _Needs) raises:
        spec.fits = n <= _MaxPositions
        if spec.fits and n:
            spec.scratch = 8 * Self.Work.requirements(n).scratch

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
    ) raises -> Self.Action.Out:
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
        var q = job^.select(action.pred.copy(), action.project.copy())
        comptime if Self.compact:
            enqueue(store.ctx, q, Compact(), work)
        else:
            enqueue(store.ctx, q, Count(), work)
        var hits = Int(store.scalar(i+1, work.count()))
        comptime if Self.compact:
            var values = List[Scalar[Self.Y]]()
            if hits:
                var prefix = work.output().create_sub_buffer[Self.Y](0, hits)
                values = store.read(i+2, prefix)
            return rebind_var[Self.Action.Out](values^)
        else:
            return rebind_var[Self.Action.Out](hits)


struct _GPUReduce[P: ParallelMonoid](_Terminal):
    comptime Action = _Reduce[Self.P]
    comptime D = Self.Action.D
    comptime Out = Self.Action.Out
    comptime Word = _ScalarWords[Self.D]

    @staticmethod
    def size(action: Self.Action, n: Int, mut spec: _Needs) raises:
        spec.fits = n <= _MaxPositions
        if spec.fits and n:
            spec.scratch = reduction_scratch[Self.Word](n) * size_of[Scalar[Self.D]]()

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
    ) raises -> Self.Action.Out:
        comptime assert Self.Action.Out == Scalar[Self.D]
        var scratch = store.device[Self.D](i, reduction_scratch[Self.Word](len(job)))
        var answer = store.device[Self.D](i+1, 1)
        enqueue[Self.Word](store.ctx, job, action.request, scratch, answer)
        var value = store.scalar(i+1, answer)
        return rebind_var[Self.Action.Out](value)


struct _GPUPrefix[P: ParallelMonoid, reverse: Bool, exclusive: Bool](_Terminal):
    comptime Action = _Prefix[Self.P, Self.reverse, Self.exclusive]
    comptime D = Self.Action.D
    comptime Word = _ScalarWords[Self.D]

    @staticmethod
    def size(action: Self.Action, n: Int, mut spec: _Needs) raises:
        var rows = action.request.rows
        var width = _width(n, rows)
        spec.fits = _batch_fits(width, rows)
        if spec.fits:
            spec.scratch = prefix_scratch[Self.Word](Batch(rows, width)) * size_of[Scalar[Self.D]]()

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
    ) raises -> Self.Action.Out:
        var rows = action.request.rows
        var shape = Batch(rows, _width(len(job), rows))
        var scratch = store.device[Self.D](i, prefix_scratch[Self.Word](shape))
        var finals = store.device[Self.D](i+1, rows)
        var output = store.device[Self.D](i+2, len(job))
        enqueue[Self.Word](store.ctx, job, action.request, scratch, finals, output)
        return store.read_pair(i+1, finals, output)


struct _GPUScan[
    C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
    step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
](_Terminal):
    comptime Action = _Scan[Self.C, Self.X, Self.Y, Self.step, Self.reverse, Self.o]
    comptime c = Self.Action.c
    comptime y = Self.Action.y

    @staticmethod
    def size(action: Self.Action, n: Int, mut spec: _Needs) raises:
        spec.fits = _batch_fits(_width(n, action.request.rows), action.request.rows)

    @staticmethod
    def _advance[B: _DeviceBinding](
        var carry: Scalar[Self.c], var x: B.View.Element,
    ) -> Tuple[Scalar[Self.c], Scalar[Self.y]]:
        # A native step's exact signature is part of its type. Adapt the
        # scalar codec aliases only after checking all three equalities.
        comptime assert B.View.Element == Self.X and _NativeScalar[Self.C] and _NativeScalar[Self.Y]
        var next = Self.step(rebind_var[Self.C](carry), rebind_var[Self.X](x^))
        return rebind_var[Tuple[Scalar[Self.c], Scalar[Self.y]]](next^)

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
    ) raises -> Self.Action.Out:
        comptime assert B.View.Element == Self.X and _NativeScalar[Self.C] and _NativeScalar[Self.Y]
        var seeds = store.upload(i, rebind[Span[Scalar[Self.c], Self.o]](action.seeds))
        var finals = store.device[Self.c](i+1, len(seeds))
        var output = store.device[Self.y](i+2, len(job))
        var starts = _resident(seeds)
        var shape = Batch(len(seeds), _width(len(job), len(seeds)))
        enqueue_scan[_ScalarWords[Self.c], _ScalarWords[Self.y], Self._advance[B], Self.reverse](
            store.ctx, job._binding, starts, shape,
            TileTensor(finals, row_major(len(seeds))), TileTensor(output, row_major(len(job))),
        )
        return rebind_var[Self.Action.Out](store.read_pair(i+1, finals, output))


struct _MAX(_Targets, _Captures):
    comptime Accepts[F: Movable & Deinitable] = _can_encode[F]()
    comptime Write[dtype: DType] = _GPUWrite[dtype]
    comptime Fork[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool] = _GPUFork[L, R, expensive]
    comptime Select[P: Unary & Copyable, F: Unary & Copyable, compact: Bool] = _GPUSelect[P, F, compact]
    comptime Reduce[P: ParallelMonoid] = _GPUReduce[P]
    comptime Prefix[P: ParallelMonoid, reverse: Bool, exclusive: Bool] = _GPUPrefix[P, reverse, exclusive]
    comptime Scan[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
    ] = _GPUScan[C, X, Y, step, reverse, o]


struct _DeviceInputs[*Xs: _Source]:
    @staticmethod
    def device[N: _Node, A: _Action, *Bs: ArrayBinding & Copyable](
        mut store: _Buffers, job: N, action: A, args: VariadicPack[False, *Self.Xs],
        used: Int, domain: _Stride, mut offsets: Array[Int, Self.Xs.length], *bound: *Bs,
    ) raises -> A.Out:
        comptime i = Bs.length
        comptime if i == Self.Xs.length:
            # Plain zips need only the staged prefixes. Preserve the
            # contiguous MAX layout when no axis needs rebasing.
            comptime Candidate = Expression[N.Projected[*Bs] if N.Windowed else N.Bound[*Bs]]
            var candidate: Candidate
            comptime if N.Windowed:
                candidate = rebind_var[Candidate](job._project[*Bs](
                    bound, rebind[Array[Int, Bs.length]](offsets), domain
                ))
            else:
                candidate = rebind_var[Candidate](job._bind[*Bs](bound))
            comptime B = downcast[type_of(candidate).B._Source, _DeviceBinding]
            comptime assert type_of(candidate).B == TensorExpr[B]
            comptime T = downcast[A.Adapter[_MAX], _Terminal]
            comptime assert T.Action == A
            return rebind_var[A.Out](T.device(rebind[T.Action](action), store, rebind_var[Expression[TensorExpr[B]]](candidate^), used))
        elif N.Uses[i]:
            var area = job._demand[i](domain)
            if not args[i]._resident():
                offsets[i] = area.start
            var buf = args[i]._stage(store, used, area)
            var desc = _resident(buf)
            return Self.device(store, job, action, args, used + Int(not args[i]._resident()), domain, offsets, *bound, desc)
        else:
            return Self.device(store, job, action, args, used, domain, offsets, *bound, args[i]._host())


struct Executor(Execution):
    """Run portable array jobs with reusable staging on one MAX stream.

    A synchronous run authorizes transfers and a completion wait on a
    selected GPU path. It returns a fresh host list. Hold the executor
    through a successful finish if a device operation raises.
    """
    comptime _Admits[N: _Node, A: _Action] = N.Accepts[_MAX] and downcast[A.Adapter[_MAX], _Terminal].Encodable
    var _store: _Buffers
    var costs: Optional[DenseCosts]
    var tuning: Tuning
    var force: Optional[_Backend]

    def _tuning(ref self) -> ref[self] Tuning:
        return self.tuning

    def __init__(
        out self, ctx: DeviceContext[], *, var costs: Optional[DenseCosts] = None,
        var force: Optional[_Backend] = None,
    ):
        self._store = _Buffers(ctx.copy(), List[_Pair](), False, False,
                               List[_Pair](), List[DeviceBuffer[.uint8]](), _Traffic(0, 0, 0, 0, 0))
        self.costs = costs^
        self.force = force^
        self.tuning = Tuning()

    def finish(mut self) raises:
        """Confirm completion before reuse after a failed submission."""
        self._store.finish()


    def _settings(self) raises -> _Settings:
        self._store._ready()
        return _Settings(String(self._store.ctx.api()), self.costs.copy(), self.force.copy())

    def _size[A: _Action](self, action: A, n: Int, mut spec: _Needs) raises:
        comptime T = downcast[A.Adapter[_MAX], _Terminal]
        comptime assert T.Action == A
        T.size(rebind[T.Action](action), n, spec)

    def _launch[N: _Node, A: _Action, *Xs: _Source](
        mut self, job: N, action: A, args: VariadicPack[False, *Xs], n: Int,
    ) raises -> A.Out:
        var offsets = Array[Int, Xs.length](fill=0)
        return _DeviceInputs[*Xs].device(self._store, job, action, args, 0, _Stride(0, n, 1), offsets)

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
    ) raises -> _GPUSelect[P, F, T == Compact].Work where T == Count or T == Compact:
        """Queue a guarded terminal. Keep the count and valid prefix on device."""
        var selected = job.bind(*args)
        comptime B = downcast[N.Bound[*Bs]._Source, _DeviceBinding]
        comptime assert N.Bound[*Bs] == TensorExpr[B]
        ref query = rebind[TensorSelection[B, P, F]](selected)
        self._begin()
        var work = _GPUSelect[P, F, T == Compact].Work.allocate(self._store.ctx, max(1, len(query._source)))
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
        return self._store.read(0, result)
