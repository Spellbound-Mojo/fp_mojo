"""Submit resident computations and explicitly transfer native MAX buffers."""

from std.builtin.variadics import TypeList
from layout import TileTensor, MutTileTensor, TensorLayout, row_major
from layout.tensor_engine import TensorEngine
from max.gpu.host import DeviceBuffer, DeviceContext
from std.builtin.rebind import downcast, rebind_var
from fp.arrays._expression import ArrayBinding, Expression
from fp.arrays._terminals import Count, Compact, Dense, _GuardRequest, _require_slots
from fp.arrays._execution import _Arguments
from fp.arrays._actions import _Kept, _SelectionResult, _Fork
from fp.callables.protocols import Unary
from fp.iteration._properties import _ScalarDType
from fp.arrays._plan import _Node
from fp.arrays._jobs import Plan, _Query, _Counting, _Forked
from _fp_gpu._binding import _DeviceBinding, _TensorBinding
from .arrays import _Submitted
from ._buffers import _Buffers
from ._expression import TensorExpr, resident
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


def _collect_selection[
    compact: Bool, d: DType, y: DType, into: Bool = False, o: MutOrigin = MutUnsafeUntrackedOrigin,
](
    mut store: _Buffers, work: _Submitted[compact, d, y].Work,
    output: Span[Scalar[y], o] if into else type_of(None),
) raises -> _SelectionResult[compact, y, into]:
    # Read the count first. The rest of the output is uninitialized and
    # even a full-capacity download followed by truncation would read it.
    comptime Out = _SelectionResult[compact, y, into]
    var hits = Int(store.scalar(work.count()))
    comptime if compact:
        if hits:
            var prefix = work.output().create_sub_buffer[y](0, hits)
            comptime if into:
                _require_slots(hits, len(output))
                store.read_into(prefix, output)
            else:
                return rebind_var[Out](store.read(prefix))
        comptime if not into:
            return rebind_var[Out](List[Scalar[y]]())
        else:
            return rebind_var[Out](hits)
    else:
        return rebind_var[Out](hits)


comptime _Pending[P: Unary & Copyable, F: Unary & Copyable, compact: Bool] = _Submitted[
    compact, _Kept[P, F, compact].D, _Kept[P, F, compact].Y,
]


# A queued result owns its output or borrows a supplied destination.
# Physical bindings remain local to submission, including native tile origins.
trait _Queued:
    comptime Out: Movable & Deinitable

    def write[B: ArrayBinding](self, mut store: _Buffers, var job: Expression[B]) raises -> Self.Out: ...


@fieldwise_init
struct _Allocate[d: DType](_Queued):
    comptime Out = DeviceBuffer[Self.d]

    def write[B: ArrayBinding](self, mut store: _Buffers, var job: Expression[B]) raises -> Self.Out:
        var output = store.allocate[Self.d](len(job))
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
    comptime Out = _Pending[Self.P, Self.F, Self.T == Compact].Work
    var action: _Kept[Self.P, Self.F, Self.T == Compact]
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


@fieldwise_init
struct _Branches[L: Unary & Copyable, R: Unary & Copyable, costly: Bool](_Queued):
    comptime F = _Fork[Self.L, Self.R, Self.costly]
    comptime Out = Tuple[DeviceBuffer[Self.F.A], DeviceBuffer[Self.F.B]]
    var left: Self.L
    var right: Self.R

    def _outputs[B: ArrayBinding & Copyable](self, mut store: _Buffers, binding: B) raises -> Self.Out:
        var a = _Allocate[Self.F.A]().write(store, Expression(binding.copy()).map(self.left.copy()))
        var b = _Allocate[Self.F.B]().write(store, Expression(binding.copy()).map(self.right.copy()))
        return (a^, b^)

    def write[B: ArrayBinding](self, mut store: _Buffers, var job: Expression[B]) raises -> Self.Out:
        comptime S = downcast[B._Source, _DeviceBinding]
        comptime assert B == TensorExpr[S]
        var input = rebind_var[TensorExpr[S]](job^.into_binding())
        comptime if Self.F.Policy.Store:
            var temp = store.allocate[Self.F.D](len(input))
            var ready = input^.prepare[2, Self.costly](store.ctx, TileTensor(temp, row_major(len(temp))))
            return self._outputs(store, ready)
        else:
            return self._outputs(store, input)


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
        return _queue(ex, job, action, args, *bound, resident(buffer))


__extension TileTensor(_NativeSlot):
    @staticmethod
    def _fp_dtype() -> DType:
        return Self.dtype

    @staticmethod
    def _fp_next[N: _Node, A: _Queued, Xs: TypeList[Trait=Movable & Deinitable, ...], *Bs: ArrayBinding & Copyable](
        mut ex: Executor, job: N, action: A, args: VariadicPack[False, *Xs], *bound: *Bs,
    ) raises -> A.Out:
        # Restate the native layout and engine before as_imm. Mojo 1.3
        # cannot infer this tile signature from the extension receiver.
        comptime T = TileTensor[Self.dtype, Self.LayoutType, Self.origin, Engine=Self.Engine]
        comptime assert Self == T
        return _queue(ex, job, action, args, *bound, resident(rebind[T](args[Bs.length]).as_imm()))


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


struct Executor(Movable):
    """Own queued storage on a single MAX stream.

    Upload host inputs explicitly. Submit only buffers or tiles on this
    stream. Keep borrowed owners live and unchanged until a successful
    read or finish. After a failed enqueue, finish before further work.
    """
    var _store: _Buffers

    def __init__(out self, ctx: DeviceContext[]):
        """Queue work on the stream associated with `ctx`.

        Args:
            ctx: The MAX context for all buffers and submissions on this executor.
        """
        self._store = _Buffers(ctx)

    def finish(mut self) raises:
        """Confirm completion before releasing owners or recovering from an error.

        Raises:
            Error: MAX reports a failure while synchronizing the stream.
        """
        self._store.finish()

    def _begin(mut self) raises:
        if self._store.pending and not self._store.chaining:
            raise Error("confirm completion before further submissions")
        _require_device(self._store.ctx)
        # Until the complete enqueue succeeds, only finish is permitted.
        self._store.pending = True
        self._store.chaining = False

    def upload[dtype: DType](mut self, xs: List[Scalar[dtype]]) raises -> DeviceBuffer[dtype]:
        """Queue one snapshot. The returned native buffer survives finish.

        Parameters:
            dtype: Element type on both sides of the transfer.

        Args:
            xs: Host values to snapshot before this call returns.

        Returns:
            An owned device buffer. Later operations on the same stream may read it immediately.

        Raises:
            Error: The stream is unavailable or MAX cannot allocate or queue the copy.
        """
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

        Parameters:
            N: Producer of the mapped items.
            d: Element type of the destination.
            Bs: Types of the resident inputs.

        Args:
            job: The lazy expression to evaluate on this stream.
            output: Disjoint device buffer for the mapped positions.
            args: Resident inputs in the order of the job’s numbered slots.

        Raises:
            Error: The device, dimensions or storage are incompatible, or MAX cannot queue the work.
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

    def submit[
        N: _Node, L: Unary & Copyable, R: Unary & Copyable, costly: Bool, *Bs: Movable & Deinitable,
    ](
        mut self, job: _Forked[N, L, R, costly], *args: *Bs,
    ) raises -> _Branches[L, R, costly].Out:
        """Queue both consumers, retaining any shared intermediate through finish.

        Parameters:
            N: Shared input producer.
            L: Mapping operation for the first result.
            R: Mapping operation for the second result.
            costly: Whether the two branches share a materialized intermediate.
            Bs: Types of the resident inputs.

        Args:
            job: The lazy expression to evaluate on this stream.
            args: Resident inputs in the order of the job’s numbered slots.

        Returns:
            A pair of resident outputs in branch order. Wait before reusing their input storage.

        Raises:
            Error: The device, dimensions or storage are incompatible, or MAX cannot queue the work.
        """
        return _queue(self, job._producer(), _Branches[L, R, costly](job.left.copy(), job.right.copy()), args)

    def submit[N: _Node, P: Unary & Copyable, F: Unary & Copyable, *Bs: Movable & Deinitable](
        mut self, job: _Query[N, P, F], *args: *Bs,
    ) raises -> _Pending[P, F, True] where Bs[0] != Compact and Bs[0] != Count:
        """Submit a guarded job and retain its count and compacted prefix."""
        return _Pending[P, F, True](self.submit[N, P, F, Compact, *Bs](job, Compact(), *args))

    def submit[N: _Node, P: Unary & Copyable, F: Unary & Copyable, *Bs: Movable & Deinitable](
        mut self, job: _Counting[_Query[N, P, F]], *args: *Bs,
    ) raises -> _Pending[P, F, False]:
        """Submit a guarded count without requesting its projection."""
        return _Pending[P, F, False](self.submit[N, P, F, Count, *Bs](job.job, Count(), *args))

    def submit[N: _Node, *Bs: Movable & Deinitable](
        mut self, job: Plan[N], *args: *Bs,
    ) raises -> DeviceBuffer[_ScalarDType[N.Bound[*Bs.Map[_Shape]()].Element]]:
        """Queue a dense producer on resident tensor slots without a wait.

        Parameters:
            N: Input producer.
            Bs: Types of the resident inputs.

        Args:
            job: The lazy expression to evaluate on this stream.
            args: Resident inputs in the order of the job’s numbered slots.

        Returns:
            A device buffer whose length matches the bound expression.

        Raises:
            Error: The device, dimensions or storage are incompatible, or MAX cannot queue the work.
        """
        comptime d = _ScalarDType[N.Bound[*Bs.Map[_Shape]()].Element]
        return _queue(self, job._producer(), _Allocate[d](), args)

    def submit[
        N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest,
        *Bs: Movable & Deinitable,
    ](
        mut self, job: _Query[N, P, F], request: T, *args: *Bs,
    ) raises -> _Pending[P, F, T == Compact].Work where T == Count or T == Compact:
        """Queue a guarded terminal. Keep the count and valid prefix on device."""
        var action = _Arguments[*Bs].keep(job.predicate, job.projection, request)
        return _queue(self, job._producer(), _Gather[P, F, T](action^, request.copy()), args)

    def read[compact: Bool, d: DType, y: DType](
        mut self, result: _Submitted[compact, d, y],
    ) raises -> _SelectionResult[compact, y]:
        """Wait for a submitted selection and return its count or matching values.

        Use the submitting executor. A nonempty compaction waits again
        to copy only the initialized prefix into an independent list.

        Parameters:
            compact: Whether the request produced matching values.
            d: Source element type.
            y: Projected element type.

        Args:
            result: The result queued by this executor.

        Returns:
            The match count for a count request, or an owned list in source order for compaction.

        Raises:
            Error: The result belongs to another stream or the transfer or wait fails.
        """
        self._begin()
        return _collect_selection[compact, d, y](self._store, result._work, None)

    def read_into[d: DType, y: DType](
        mut self, result: _Submitted[True, d, y], mut output: List[Scalar[y]],
    ) raises -> Int:
        """Wait for matches and copy only their live prefix into disjoint storage.

        Parameters:
            d: Source element type.
            y: Projected element type.

        Args:
            result: The result queued by this executor.
            output: Initialized destination with room for every copied element.

        Returns:
            The number of values written. Later elements of the list stay unchanged.

        Raises:
            Error: The destination is too short or the result cannot be read on this stream.
        """
        return self.read_into(result, Span(output))

    def read_into[d: DType, y: DType, o: MutOrigin](
        mut self, result: _Submitted[True, d, y], output: Span[Scalar[y], o],
    ) raises -> Int:
        """Read the count, then check space before transferring any matches."""
        self._begin()
        return _collect_selection[True, d, y, True, o](self._store, result._work, output)

    def read_into[d: DType](mut self, result: DeviceBuffer[d], mut output: List[Scalar[d]]) raises:
        """Wait and copy a buffer into initialized storage, preserving the suffix."""
        self.read_into(result, Span(output))

    def read_into[d: DType, o: MutOrigin](mut self, result: DeviceBuffer[d], output: Span[Scalar[d], o]) raises:
        """Check capacity before transferring a dense result."""
        _require_slots(len(result), len(output))
        self._begin()
        self._store.read_into(result, output)

    def read[dtype: DType](mut self, result: DeviceBuffer[dtype]) raises -> List[Scalar[dtype]]:
        """Copy exactly this native buffer to an owned list and finish the stream."""
        self._begin()
        return self._store.read(result)
