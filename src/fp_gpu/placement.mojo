"""MAX-specific requirements and submissions for the shared array executor."""

from std.builtin.variadics import TypeList
from std.collections import Array
from layout import TileTensor, MutTileTensor, TensorLayout, row_major
from layout.tensor_engine import TensorEngine
from max.gpu.host import DeviceBuffer, DeviceContext, HostBuffer
from std.sys.info import size_of
from std.builtin.rebind import downcast, rebind_var
from fp.arrays._expression import ArrayBinding, Expression
from fp.arrays._terminals import Count, Compact, Dense, _GuardRequest, _require_slots
from fp.arrays._execution import (
    DenseCosts, Tuning, Report, Exclusion, _Arguments, _Resources, _describe, ArraySource, _Operand, Execution, _Settings,
)
from fp.arrays._actions import (
    _write_host, _Action, _Needs, _Targets, _Write, _Into, _Fork, _Select, _SelectionResult, _Reduce, _Prefix, _Scan,
)
from fp.callables.protocols import Unary
from fp.algebra._parallel import ParallelMonoid
from fp._internal.levels import _MaxPositions
from _fp_gpu._rows import _batch_fits
from _fp_gpu._value_codec import _ScalarWords
from .arrays import _Submitted, WorkspaceSize
from .algebra import reduction_scratch, prefix_scratch, enqueue_prefix, enqueue_scan
from .batching import Batch
from fp.arrays.indexed import Indexed, indexed
from fp.iteration._sources import _IndexedView
from fp.iteration._properties import _ScalarDType, _NativeScalar
from ._buffers import _Buffers
from _fp_gpu._binding import _DeviceBinding, _TensorBinding
from fp.arrays._plan import Plan, _Node, _Query, _Counting, _Captures, _Interval
from fp.iteration._placement import _Backend, _Decision
from ._expression import TensorExpr, TensorSelection, resident as _resident, tensor, _can_encode
from .terminals import enqueue, _require_device


def _write_device[B: ArrayBinding, dtype: DType](
    ctx: DeviceContext, job: Expression[B], mut output: DeviceBuffer[dtype],
) raises:
    _write_device(ctx, job, TileTensor(output, row_major(len(output))))


def _write_device[B: ArrayBinding, dtype: DType, L: TensorLayout, E: TensorEngine](
    ctx: DeviceContext, job: Expression[B], output: MutTileTensor[dtype, L, _, Engine=E],
) raises:
    # A bound plan hides the native tensor type behind its associated
    # binding. Restore that signature only after proving exact identity.
    comptime Source = downcast[B._Source, _DeviceBinding]
    comptime assert B == TensorExpr[Source]
    enqueue(ctx, rebind[Expression[TensorExpr[Source]]](job), Dense(), output)


def _prepare_dense[N: _Node, dtype: DType, result: DType](
    ctx: DeviceContext, job: Plan[N], source: HostBuffer[dtype],
    output: HostBuffer[result], staged: Int, destination: Int,
    allow_transfer: Bool, allow_wait: Bool, resident: Bool,
    costs: Optional[DenseCosts], force: Optional[_Backend],
) raises -> Tuple[Report, type_of(job.bind(indexed(source.as_span())))]:
    var host = job.bind(indexed(source.as_span()))
    comptime B = type_of(host).B
    var length = len(source)
    if len(output) != len(host):
        raise Error("automatic execution needs exactly one slot per result")
    comptime V = downcast[B._Source, _IndexedView]
    comptime assert B == Indexed[V] and V.Element == Scalar[result]
    var spec = _Write[result]().needs(rebind[Indexed[V]](host._binding)._view)
    var report = _describe(
        len(host), packs=spec.packs, prefer=spec.prefer,
        accelerator=ctx.api() != "cpu", encodable=Executor._Admits[N, _Write[result]],
        storage=staged == length and destination == len(host),
        limit=max(length, job._node._index_limit()),
        upload=0 if resident else length * size_of[Scalar[dtype]](),
        download=spec.download, resident=resident, allow_transfer=allow_transfer,
        allow_wait=allow_wait, costs=costs, force=force,
    )
    return (report^, host^)


def explain[N: _Node, dtype: DType, result: DType](
    ctx: DeviceContext, job: Plan[N], request: Dense,
    source: HostBuffer[dtype], output: HostBuffer[result],
    staged: DeviceBuffer[dtype], destination: DeviceBuffer[result],
    *, allow_transfer: Bool = False, allow_wait: Bool = False, resident: Bool = False,
    costs: Optional[DenseCosts] = None, force: Optional[_Backend] = None,
) raises -> Report:
    """Inspect a dense request without allocating buffers or submitting work."""
    var (report, _) = _prepare_dense(
        ctx, job, source, output, len(staged), len(destination),
        allow_transfer, allow_wait, resident, costs, force,
    )
    return report^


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
    var (report, host) = _prepare_dense(
        ctx, job, source, output, len(staged), len(destination),
        allow_transfer, allow_wait, resident, costs, force,
    )
    var decision = report._require()
    comptime if Executor._Admits[N, _Write[result]]:
        if decision.backend == .device:
            var candidate = job.bind(_resident(staged))
            if not resident:
                ctx.enqueue_copy(staged, source)
            _write_device(ctx, candidate, destination)
            ctx.enqueue_copy(output, destination)
            ctx.synchronize()
            return decision^
    _write_host(host, output.as_span(), decision.backend)
    return decision^


def source[dtype: DType, o: ImmOrigin](
    xs: Span[Scalar[dtype], o],
) -> _Operand[dtype, o, DeviceBuffer[dtype]]:
    """Borrow one contiguous host range."""
    return _Operand(xs, Optional[DeviceBuffer[dtype]]())


def source[dtype: DType](xs: List[Scalar[dtype]]) -> _Operand[dtype, origin_of(xs[0]), DeviceBuffer[dtype]]:
    """Borrow one ordinary host slot."""
    return source(Span(xs))


def source[dtype: DType](
    xs: List[Scalar[dtype]], mirror: DeviceBuffer[dtype],
) raises -> _Operand[dtype, origin_of(xs[0]), DeviceBuffer[dtype]]:
    """Borrow host data with an identical, up-to-date copy on this stream."""
    return source(Span(xs), mirror)


def source[dtype: DType, o: ImmOrigin](
    xs: Span[Scalar[dtype], o], mirror: DeviceBuffer[dtype],
) raises -> _Operand[dtype, o, DeviceBuffer[dtype]]:
    """Borrow the range with an identical mirror on this stream."""
    if len(xs) != len(mirror):
        raise Error("device mirror must match host length")
    return _Operand(xs, Optional(mirror.copy()))


trait _Terminal:
    comptime Encodable: Bool = True
    comptime Layout: Copyable & Deinitable = NoneType
    comptime Action: _Action

    @staticmethod
    def size(action: Self.Action, n: Int, mut spec: _Needs) raises -> Optional[Self.Layout]:
        return None

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
        layout: Optional[Self.Layout],
    ) raises -> Self.Action.Out: ...


struct _GPUWrite[dtype: DType](_Terminal):
    comptime Action = _Write[Self.dtype]

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
        layout: Optional[Self.Layout],
    ) raises -> Self.Action.Out:
        var output = Self.produce(store, job, i)
        return store.read(i, output)

    @staticmethod
    def produce[B: _DeviceBinding](
        mut store: _Buffers, job: Expression[TensorExpr[B]], i: Int,
    ) raises -> DeviceBuffer[Self.dtype]:
        var output = store.device[Self.dtype](i, len(job))
        _write_device(store.ctx, job, output)
        return output^


struct _GPUInto[dtype: DType, o: MutOrigin](_Terminal):
    comptime Action = _Into[Self.dtype, Self.o]

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
        layout: Optional[Self.Layout],
    ) raises -> Self.Action.Out:
        var output = _GPUWrite[Self.dtype].produce(store, job, i)
        store.read_into(i, output, action.output)
        return None


struct _GPUFork[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool](_Terminal):
    comptime Encodable = _can_encode[Self.L]() and _can_encode[Self.R]()
    comptime Action = _Fork[Self.L, Self.R, Self.expensive]

    @staticmethod
    def _outputs[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, binding: TensorExpr[B], i: Int,
    ) raises -> Self.Action.Out:
        var a = store.device[Self.Action.A](i, len(binding))
        var b = store.device[Self.Action.B](i+1, len(binding))
        _write_device(store.ctx, Expression(binding.copy()).map(action.left.copy()), a)
        _write_device(store.ctx, Expression(binding.copy()).map(action.right.copy()), b)
        return store.read_pair(i, a, b)

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
        layout: Optional[Self.Layout],
    ) raises -> Self.Action.Out:
        comptime if Self.Action.Policy.Store:
            var temp = store.device[Self.Action.D](i, len(job))
            var ready = job^.into_binding().prepare[2, Self.expensive](
                store.ctx, TileTensor(temp, row_major(len(temp))),
            )
            return Self._outputs(action, store, ready, i+1)
        else:
            return Self._outputs(action, store, job._binding, i)


def _collect_selection[
    compact: Bool, d: DType, y: DType, into: Bool = False, o: MutOrigin = MutUnsafeUntrackedOrigin,
](
    mut store: _Buffers, i: Int, work: _Submitted[compact, d, y].Work,
    output: Span[Scalar[y], o] if into else type_of(None),
) raises -> _SelectionResult[compact, y, into]:
    # Read the count first. The rest of the output is uninitialized and
    # even a full-capacity download followed by truncation would read it.
    comptime Out = _SelectionResult[compact, y, into]
    var hits = Int(store.scalar(i, work.count()))
    comptime if compact:
        if hits:
            var prefix = work.output().create_sub_buffer[y](0, hits)
            comptime if into:
                _require_slots(hits, len(output))
                store.read_into(i+1, prefix, output)
            else:
                return rebind_var[Out](store.read(i+1, prefix))
        comptime if not into:
            return rebind_var[Out](List[Scalar[y]]())
        else:
            return rebind_var[Out](hits)
    else:
        return rebind_var[Out](hits)


struct _GPUSelect[P: Unary & Copyable, F: Unary & Copyable, compact: Bool, into: Bool = False, o: MutOrigin = MutUnsafeUntrackedOrigin](_Terminal):
    comptime Layout = WorkspaceSize
    comptime Encodable = _can_encode[Self.P]() and _can_encode[Self.F]()
    comptime Action = _Select[Self.P, Self.F, Self.compact, Self.into, Self.o]
    comptime D = Self.Action.D
    comptime Y = Self.Action.Y
    comptime Pending = _Submitted[Self.compact, Self.D, Self.Y]
    comptime Work = Self.Pending.Work

    @staticmethod
    def size(action: Self.Action, n: Int, mut spec: _Needs) raises -> Optional[Self.Layout]:
        spec.fits = n <= _MaxPositions
        if spec.fits and n:
            var slots = Self.Work.requirements(n)
            spec.scratch = size_of[Int64]() * slots.scratch
            return Optional(slots^)
        return None

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
        layout: Optional[Self.Layout],
    ) raises -> Self.Action.Out:
        var n = len(job)
        ref spec = layout.value()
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
        return _collect_selection[Self.compact, Self.D, Self.Y, Self.into, Self.o](store, i+1, work, action.output)


struct _GPUReduce[P: ParallelMonoid](_Terminal):
    comptime Layout = Int
    comptime Action = _Reduce[Self.P]
    comptime D = Self.Action.D
    comptime Out = Self.Action.Out
    comptime Word = _ScalarWords[Self.D]

    @staticmethod
    def size(action: Self.Action, n: Int, mut spec: _Needs) raises -> Optional[Self.Layout]:
        spec.fits = n <= _MaxPositions
        if spec.fits and n:
            var words = reduction_scratch[Self.Word](n)
            spec.scratch = words * size_of[Scalar[Self.D]]()
            return Optional(words)
        return None

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
        layout: Optional[Self.Layout],
    ) raises -> Self.Action.Out:
        comptime assert Self.Action.Out == Scalar[Self.D]
        var scratch = store.device[Self.D](i, layout.value())
        var answer = store.device[Self.D](i+1, 1)
        enqueue[Self.Word](store.ctx, job, action.request, scratch, answer)
        var value = store.scalar(i+1, answer)
        return rebind_var[Self.Action.Out](value)


def _batch(rows: Int, mut spec: _Needs) raises -> Optional[Batch]:
    # Unrepresentable native dimensions exclude this candidate. The CPU
    # request has already validated the logical row width.
    spec.fits = _batch_fits(spec.width, rows)
    if spec.fits:
        return Optional(Batch(rows, spec.width))
    return None


struct _GPUPrefix[P: ParallelMonoid, reverse: Bool, exclusive: Bool](_Terminal):
    comptime Layout = Tuple[Batch, Int]
    comptime Action = _Prefix[Self.P, Self.reverse, Self.exclusive]
    comptime D = Self.Action.D
    comptime Word = _ScalarWords[Self.D]

    @staticmethod
    def size(action: Self.Action, n: Int, mut spec: _Needs) raises -> Optional[Self.Layout]:
        var shape = _batch(action.request.rows, spec)
        if shape:
            var words = prefix_scratch[Self.Word](shape.value())
            spec.scratch = words * size_of[Scalar[Self.D]]()
            return Optional((shape.take(), words))
        return None

    @staticmethod
    def device[B: _DeviceBinding](
        action: Self.Action, mut store: _Buffers, var job: Expression[TensorExpr[B]], i: Int,
        layout: Optional[Self.Layout],
    ) raises -> Self.Action.Out:
        var rows = action.request.rows
        ref shape = layout.value()[0]
        var scratch = store.device[Self.D](i, layout.value()[1])
        var finals = store.device[Self.D](i+1, rows)
        var output = store.device[Self.D](i+2, len(job))
        enqueue_prefix[Self.P, Self.Word, Self.reverse, Self.exclusive](
            store.ctx, job._binding, shape, scratch, finals, output,
        )
        return store.read_pair(i+1, finals, output)


struct _GPUScan[
    C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
    step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
](_Terminal):
    comptime Layout = Batch
    comptime Action = _Scan[Self.C, Self.X, Self.Y, Self.step, Self.reverse, Self.o]
    comptime c = Self.Action.c
    comptime y = Self.Action.y

    @staticmethod
    def size(action: Self.Action, n: Int, mut spec: _Needs) raises -> Optional[Self.Layout]:
        return _batch(action.request.rows, spec)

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
        layout: Optional[Self.Layout],
    ) raises -> Self.Action.Out:
        comptime assert B.View.Element == Self.X and _NativeScalar[Self.C] and _NativeScalar[Self.Y]
        var seeds = store.upload(i, rebind[Span[Scalar[Self.c], Self.o]](action.seeds))
        var finals = store.device[Self.c](i+1, len(seeds))
        var output = store.device[Self.y](i+2, len(job))
        var starts = _resident(seeds)
        ref shape = layout.value()
        enqueue_scan[_ScalarWords[Self.c], _ScalarWords[Self.y], Self._advance[B], Self.reverse](
            store.ctx, job._binding, starts, shape,
            TileTensor(finals, row_major(len(seeds))), TileTensor(output, row_major(len(job))),
        )
        return rebind_var[Self.Action.Out](store.read_pair(i+1, finals, output))


struct _MAX(_Targets, _Captures):
    comptime Accepts[F: Movable & Deinitable] = _can_encode[F]()
    comptime Write[dtype: DType] = _GPUWrite[dtype]
    comptime Into[dtype: DType, o: MutOrigin] = _GPUInto[dtype, o]
    comptime Fork[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool] = _GPUFork[L, R, expensive]
    comptime Select[P: Unary & Copyable, F: Unary & Copyable, compact: Bool, into: Bool, o: MutOrigin] = _GPUSelect[P, F, compact, into, o]
    comptime Reduce[P: ParallelMonoid] = _GPUReduce[P]
    comptime Prefix[P: ParallelMonoid, reverse: Bool, exclusive: Bool] = _GPUPrefix[P, reverse, exclusive]
    comptime Scan[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
    ] = _GPUScan[C, X, Y, step, reverse, o]


comptime _Adapter[A: _Action] = downcast[A.Adapter[_MAX], _Terminal]


struct _DeviceInputs[*Xs: ArraySource]:
    @staticmethod
    def device[N: _Node, A: _Action, *Bs: ArrayBinding & Copyable](
        mut store: _Buffers, job: N, action: A, args: VariadicPack[False, *Self.Xs],
        used: Int, resources: _Resources[Self.Xs.length, _Adapter[A].Layout], *bound: *Bs,
    ) raises -> A.Out:
        comptime i = Bs.length
        comptime if i == Self.Xs.length:
            # Plain zips need only the staged prefixes. Preserve the
            # contiguous MAX layout when no axis needs rebasing.
            comptime Candidate = Expression[N.Projected[*Bs] if N.Windowed else N.Bound[*Bs]]
            var candidate: Candidate
            comptime if N.Windowed:
                candidate = rebind_var[Candidate](job._project[*Bs](
                    bound, rebind[Array[_Interval, Bs.length]](resources.areas), resources.domain
                ))
            else:
                candidate = rebind_var[Candidate](job._bind[*Bs](bound))
            comptime B = downcast[type_of(candidate).B._Source, _DeviceBinding]
            comptime assert type_of(candidate).B == TensorExpr[B]
            comptime T = _Adapter[A]
            comptime assert T.Action == A
            return rebind_var[A.Out](T.device(
                rebind[T.Action](action), store, rebind_var[Expression[TensorExpr[B]]](candidate^),
                used, resources.layout,
            ))
        elif N.Uses[i]:
            var buf = args[i]._stage(store, used, resources.areas[i])
            var desc = _resident(buf)
            return Self.device(store, job, action, args, used + Int(not args[i]._resident()), resources, *bound, desc)
        else:
            return Self.device(store, job, action, args, used, resources, *bound, args[i]._host())


# A queued result owns its output or borrows a supplied destination.
# Physical bindings remain local to submission, including native tile origins.
trait _Queued:
    comptime Out: Movable & Deinitable

    def write[B: ArrayBinding](self, mut store: _Buffers, var job: Expression[B]) raises -> Self.Out: ...


@fieldwise_init
struct _Allocate[d: DType](_Queued):
    comptime Out = DeviceBuffer[Self.d]

    def write[B: ArrayBinding](self, mut store: _Buffers, var job: Expression[B]) raises -> Self.Out:
        var output = store.ctx.enqueue_create_buffer[Self.d](len(job))
        store.keep(output)
        _write_device(store.ctx, job, output)
        return output^


@fieldwise_init
struct _Destination[d: DType, L: TensorLayout, o: MutOrigin, E: TensorEngine](_Queued):
    comptime Out = NoneType
    var output: MutTileTensor[Self.d, Self.L, Self.o, Engine=Self.E]

    def write[B: ArrayBinding](self, mut store: _Buffers, var job: Expression[B]) raises -> Self.Out:
        _write_device(store.ctx, job, self.output)
        return None


@fieldwise_init
struct _Gather[P: Unary & Copyable, F: Unary & Copyable, T: Copyable & Deinitable](_Queued):
    comptime Out = _GPUSelect[Self.P, Self.F, Self.T == Compact].Work
    var action: _Select[Self.P, Self.F, Self.T == Compact]
    var request: Self.T

    def write[B: ArrayBinding](self, mut store: _Buffers, var job: Expression[B]) raises -> Self.Out:
        comptime S = downcast[B._Source, _DeviceBinding]
        comptime assert B == TensorExpr[S]
        var q = rebind_var[Expression[TensorExpr[S]]](job^).select(
            self.action.pred.copy(), self.action.project.copy()
        )
        var work = Self.Out.allocate(store.ctx, max(1, len(q._source)))
        store.keep(work.count())
        store.keep(work._storage.scratch)
        comptime if Self.T == Compact:
            store.keep(work.output())
        comptime assert Self.T == Count or Self.T == Compact
        enqueue(store.ctx, q, self.request, work)
        return work^


trait _NativeSlot:
    @staticmethod
    def _fp_dtype() -> DType: ...

    @staticmethod
    def _fp_next[N: _Node, A: _Queued, Xs: TypeList[Trait=Movable & Deinitable, ...], *Bs: ArrayBinding & Copyable](
        mut ex: Executor, job: N, action: A, args: VariadicPack[False, *Xs], *bound: *Bs,
    ) raises -> A.Out: ...


__extension DeviceBuffer(_NativeSlot):
    @staticmethod
    def _fp_dtype() -> DType:
        return Self.dtype

    @staticmethod
    def _fp_next[N: _Node, A: _Queued, Xs: TypeList[Trait=Movable & Deinitable, ...], *Bs: ArrayBinding & Copyable](
        mut ex: Executor, job: N, action: A, args: VariadicPack[False, *Xs], *bound: *Bs,
    ) raises -> A.Out:
        # Copy only the shared MAX handle. Its borrow must be separate
        # from the pack used to obtain the remaining arguments.
        var buffer = rebind[Self](args[Bs.length]).copy()
        return _queue(ex, job, action, args, *bound, _resident(buffer))


__extension TileTensor(_NativeSlot):
    @staticmethod
    def _fp_dtype() -> DType:
        return Self.dtype

    @staticmethod
    def _fp_next[N: _Node, A: _Queued, Xs: TypeList[Trait=Movable & Deinitable, ...], *Bs: ArrayBinding & Copyable](
        mut ex: Executor, job: N, action: A, args: VariadicPack[False, *Xs], *bound: *Bs,
    ) raises -> A.Out:
        comptime T = TileTensor[Self.dtype, Self.LayoutType, Self.origin, Engine=Self.Engine]
        comptime assert Self == T
        return _queue(ex, job, action, args, *bound, tensor(rebind[T](args[Bs.length]).as_imm()))


# The output precision depends only on the input element types. This
# type-only stand-in keeps both sides of a zip in the tensor family.
# No value is rebound to its origin or layout. _queue uses the real ones.
comptime _Shape[X: Movable & Deinitable]: ArrayBinding & Copyable = (
    downcast[X, ArrayBinding & Copyable] if conforms_to(X, ArrayBinding & Copyable)
    else TensorExpr[_TensorBinding[downcast[X, _NativeSlot]._fp_dtype(), type_of(row_major(0)), ImmStaticOrigin]]
)


def _queue[N: _Node, A: _Queued, Xs: TypeList[Trait=Movable & Deinitable, ...], *Bs: ArrayBinding & Copyable](
    mut ex: Executor, job: N, action: A, args: VariadicPack[False, *Xs], *bound: *Bs,
) raises -> A.Out:
    comptime i = Bs.length
    comptime if i == Xs.length:
        var expr = job._bind[*Bs](bound)
        ex._begin()
        var value = action.write(ex._store, expr^)
        ex._store.chaining = True
        return value^
    elif conforms_to(Xs[i], ArrayBinding & Copyable):
        return _queue(ex, job, action, args, *bound, rebind[_Shape[Xs[i]]](args[i]).copy())
    else:
        comptime assert conforms_to(Xs[i], _NativeSlot), "expected a device buffer, rank-one tile or tensor binding"
        return downcast[Xs[i], _NativeSlot]._fp_next(ex, job, action, args, *bound)


struct Executor(Execution):
    """Run portable array jobs with reusable staging on one MAX stream.

    A synchronous run authorizes transfers and a completion wait on a
    selected GPU path. It returns a fresh host list. Hold the executor
    through a successful finish if a device operation raises.
    """
    comptime _Layout[A: _Action] = _Adapter[A].Layout
    comptime _Admits[N: _Node, A: _Action] = N.Accepts[_MAX] and _Adapter[A].Encodable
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
        self._store = _Buffers(ctx)
        self.costs = costs^
        self.force = force^
        self.tuning = Tuning()

    def finish(mut self) raises:
        """Confirm completion before reuse after a failed submission."""
        self._store.finish()


    def _settings(self) raises -> _Settings:
        self._store._ready()
        return _Settings(String(self._store.ctx.api()), self.costs.copy(), self.force.copy())

    def _size[A: _Action](self, action: A, n: Int, mut spec: _Needs) raises -> Optional[Self._Layout[A]]:
        comptime T = _Adapter[A]
        comptime assert T.Action == A
        return T.size(rebind[T.Action](action), n, spec)

    def _launch[N: _Node, A: _Action, *Xs: ArraySource](
        mut self, job: N, action: A, args: VariadicPack[False, *Xs],
        resources: _Resources[Xs.length, Self._Layout[A]],
    ) raises -> A.Out:
        return _DeviceInputs[*Xs].device(self._store, job, action, args, 0, resources)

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
        return self.upload(Span(xs))

    def upload[dtype: DType, o: ImmOrigin](mut self, xs: Span[Scalar[dtype], o]) raises -> DeviceBuffer[dtype]:
        """Queue a snapshot of exactly the supplied range."""
        self._begin()
        var input = self._store.snapshot(xs)
        self._store.chaining = True
        return input^

    def submit_into[N: _Node, d: DType, *Bs: Movable & Deinitable](
        mut self, job: Plan[N], mut output: DeviceBuffer[d], *args: *Bs,
    ) raises:
        """Queue a dense write to a disjoint caller-owned buffer on this stream.

        Keep every owner live and unchanged through finish, including on error.
        """
        self.submit_into(job, TileTensor(output, row_major(len(output))), *args)

    def submit_into[
        N: _Node, d: DType, L: TensorLayout, E: TensorEngine, *Bs: Movable & Deinitable,
    ](
        mut self, job: Plan[N], output: MutTileTensor[d, L, _, Engine=E], *args: *Bs,
    ) raises:
        """Queue a dense write to a disjoint rank-one tile on this stream.

        Keep every owner live and unchanged through finish, including on error.
        """
        _ = _queue(self, job._producer(), _Destination(output), args)

    def submit[N: _Node, *Bs: Movable & Deinitable](
        mut self, job: Plan[N], *args: *Bs,
    ) raises -> DeviceBuffer[_ScalarDType[N.Bound[*Bs.Map[_Shape]()].Element]] where Bs[0] != Dense:
        """Submit a dense job and retain its full result on the stream."""
        return self.submit[N, *Bs](job, Dense(), *args)

    def submit[N: _Node, P: Unary & Copyable, F: Unary & Copyable, *Bs: Movable & Deinitable](
        mut self, job: _Query[N, P, F], *args: *Bs,
    ) raises -> _GPUSelect[P, F, True].Pending where Bs[0] != Compact and Bs[0] != Count:
        """Submit a guarded job and retain its count and compacted prefix."""
        return _GPUSelect[P, F, True].Pending(self.submit[N, P, F, Compact, *Bs](job, Compact(), *args))

    def submit[N: _Node, P: Unary & Copyable, F: Unary & Copyable, *Bs: Movable & Deinitable](
        mut self, job: _Counting[_Query[N, P, F]], *args: *Bs,
    ) raises -> _GPUSelect[P, F, False].Pending:
        """Submit a guarded count without requesting its projection."""
        return _GPUSelect[P, F, False].Pending(self.submit[N, P, F, Count, *Bs](job.job, Count(), *args))

    def submit[N: _Node, *Bs: Movable & Deinitable](
        mut self, job: Plan[N], request: Dense, *args: *Bs,
    ) raises -> DeviceBuffer[_ScalarDType[N.Bound[*Bs.Map[_Shape]()].Element]]:
        """Queue a dense producer on resident tensor slots without a wait."""
        comptime d = _ScalarDType[N.Bound[*Bs.Map[_Shape]()].Element]
        return _queue(self, job._producer(), _Allocate[d](), args)

    def submit[
        N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest,
        *Bs: Movable & Deinitable,
    ](
        mut self, job: _Query[N, P, F], request: T, *args: *Bs,
    ) raises -> _GPUSelect[P, F, T == Compact].Work where T == Count or T == Compact:
        """Queue a guarded terminal. Keep the count and valid prefix on device."""
        var action = _Arguments[*Bs].keep(job, request)
        return _queue(self, job._producer(), _Gather[P, F, T](action^, request.copy()), args)

    def read[compact: Bool, d: DType, y: DType](
        mut self, result: _Submitted[compact, d, y],
    ) raises -> _SelectionResult[compact, y]:
        """Wait for a submitted selection and return its count or matching values.

        Use the submitting executor. A nonempty compaction waits again
        to copy only the initialized prefix into an independent list.
        """
        self._begin()
        return _collect_selection[compact, d, y](self._store, 0, result._work, None)

    def read_into[d: DType, y: DType](
        mut self, result: _Submitted[True, d, y], mut output: List[Scalar[y]],
    ) raises -> Int:
        """Wait for matches and copy only their live prefix into disjoint storage."""
        return self.read_into(result, Span(output))

    def read_into[d: DType, y: DType, o: MutOrigin](
        mut self, result: _Submitted[True, d, y], output: Span[Scalar[y], o],
    ) raises -> Int:
        """Read the count, then check space before transferring any matches."""
        self._begin()
        return _collect_selection[True, d, y, True, o](self._store, 0, result._work, output)

    def read_into[d: DType](mut self, result: DeviceBuffer[d], mut output: List[Scalar[d]]) raises:
        """Wait and copy a buffer into initialized storage, preserving the suffix."""
        self.read_into(result, Span(output))

    def read_into[d: DType, o: MutOrigin](mut self, result: DeviceBuffer[d], output: Span[Scalar[d], o]) raises:
        """Check capacity before transferring a dense result."""
        _require_slots(len(result), len(output))
        self._begin()
        self._store.read_into(0, result, output)

    def read[dtype: DType](mut self, result: DeviceBuffer[dtype]) raises -> List[Scalar[dtype]]:
        """Copy exactly this native buffer to an owned list and finish the stream."""
        self._begin()
        return self._store.read(0, result)
