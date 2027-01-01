"""Native tensor adapters for the indexed map and guarded selection executors."""

from layout import ImmTileTensor, MutTileTensor, TensorLayout
from layout.tensor_engine import TensorEngine
from max.gpu.host import DeviceBuffer, DeviceContext
from std.builtin.device_passable import DevicePassable
from std.memory import ImmPointer
from fp.callables.protocols import Unary
from fp.iteration._selection import _guarded, _Guarded, _ValidGuard
from _fp_gpu._binding import _DeviceBinding, _TensorBinding, _BoundUnary
from _fp_gpu._materialize import _enqueue_into
from _fp_gpu.selection import Workspace, WorkspaceSize, Operation


@fieldwise_init
struct _SelectionWorkspace[op: Operation, dtype: DType, result: DType](Movable):
    """Own a count and the storage required for this selection terminal."""
    comptime _Storage = Workspace[Self.op, Self.dtype, Self.result]
    var _storage: Self._Storage

    @staticmethod
    def requirements(capacity: Int) raises -> WorkspaceSize:
        """Report native slot counts without allocating or submitting."""
        return Self._Storage.requirements(capacity)

    @staticmethod
    def allocate(ctx: DeviceContext, capacity: Int) raises -> Self:
        """Allocate the terminal buffers for a positive input capacity."""
        return Self(Self._Storage.allocate(ctx, capacity))

    def output(ref self) -> ref[self] DeviceBuffer[Self.result]:
        """Borrow the output buffer. Only the counted prefix is valid."""
        # The shared workspace also supports operations without a vector.
        # Specializing to compact proves its concrete native buffer type.
        comptime assert Self.op == .compact, "count workspace has no vector output"
        return rebind[DeviceBuffer[Self.result]](self._storage.output)

    def count(ref self) -> ref[self] DeviceBuffer[.int64]:
        """Borrow the device count buffer. The length occupies position zero."""
        return self._storage.answer

    def _enqueue[
        B: _DeviceBinding, A: DevicePassable & Copyable & Deinitable,
        P: Unary & Copyable, F: Unary & Copyable, build: def(A) thin -> Tuple[P, F],
        request: Operation = Self.op, allow_empty: Bool = False,
    ](mut self, ctx: DeviceContext, source: B.Args, args: A, length: Int) raises:
        self._storage._enqueue_bound[
            B, A, _Guarded[P, F], _rule[A, P, F, build], request, allow_empty,
        ](
            ctx, source, args, length,
        )


comptime CompactWorkspace[dtype: DType, result: DType = dtype] = _SelectionWorkspace[
    .compact, dtype, result
]
comptime CountWorkspace[dtype: DType] = _SelectionWorkspace[.count, dtype, dtype]


# A raw compact workspace also accepts count-only writes. Only a
# successful inferred submission can establish which result is live.
@fieldwise_init
struct _Submitted[compact: Bool, dtype: DType, result: DType](Movable):
    comptime Work = _SelectionWorkspace[
        Operation.compact if Self.compact else Operation.count,
        Self.dtype, Self.result if Self.compact else Self.dtype,
    ]
    var _work: Self.Work

    def count(ref self) -> ref[self] DeviceBuffer[.int64]:
        """Borrow the count for a dependent submission on this stream."""
        return self._work.count()


def enqueue_into[
    A: DevicePassable & Copyable & Deinitable, F: Unary, build: def(A) thin -> F,
    dtype: DType, result: DType, L: TensorLayout, O: TensorLayout,
    o: ImmOrigin, E: TensorEngine, D: TensorEngine,
](
    ctx: DeviceContext, source: ImmTileTensor[dtype, L, o, Engine=E], ref args: A,
    output: MutTileTensor[result, O, _, Engine=D],
) raises where F.Arg == Scalar[dtype] and F.Out == Scalar[result] and F.Error == Never:
    """Submit a total independent map over a rank-one native tensor.

    The device builds the shared stage from explicit launch operands. The
    caller supplies distinct output positions disjoint from all inputs and
    keeps the owners alive through completion. A short output raises before
    submission. A longer output retains its suffix.

    Parameters:
        A: Type of the launch operands.
        F: Unary mapping operation.
        build: Construct the map from the launch operands on the device.
        dtype: Source scalar type.
        result: Output scalar type.
        L: Layout of the rank-one source.
        O: Output tile layout.
        o: Origin of the input storage.
        E: Input tensor engine.
        D: Output tensor engine.

    Args:
        ctx: MAX context for the stream that owns all operands.
        source: Input tile read by the queued map.
        args: Launch operands used to build the mapping function.
        output: Disjoint output tile with at least as many positions as the source.

    Raises:
        Error: The device, dimensions or storage are incompatible, or MAX cannot queue the work.
    """
    comptime B = _TensorBinding[dtype, L, o, E]
    # The pass-by-value tensor descriptor needs addressable storage during
    # launch encoding. Copying its descriptor retains the underlying origin.
    var tensor = source.copy()
    comptime M = _BoundUnary[B, A, F, build, origin_of(tensor), origin_of(args)]
    var bound = M.operands(ImmPointer(to=tensor), ImmPointer(to=args))
    _enqueue_into[M](ctx, bound, output, Int(source.dim[0]()))


def _rule[
    A: DevicePassable & Copyable & Deinitable, P: Unary & Copyable, F: Unary & Copyable,
    build: def(A) thin -> Tuple[P, F],
](args: A) -> _Guarded[P, F]:
    comptime assert _ValidGuard[P, F]
    var (predicate, projection) = build(args)
    return _guarded(predicate^, projection^)


def enqueue_compact[
    A: DevicePassable & Copyable & Deinitable, P: Unary & Copyable, F: Unary & Copyable,
    build: def(A) thin -> Tuple[P, F],
    dtype: DType, result: DType, L: TensorLayout, o: ImmOrigin, E: TensorEngine,
](
    ctx: DeviceContext, source: ImmTileTensor[dtype, L, o, Engine=E], args: A,
    mut workspace: CompactWorkspace[dtype, result],
) raises where (
    P.Arg == Scalar[dtype] and P.Out == Bool and F.Arg == P.Arg and F.Out == Scalar[result]
    and P.Error == Never and F.Error == Never
):
    """Submit stable guarded compaction over a nonempty rank-one tensor.

    Build the same pure predicate and projection on host and device. Only
    matches reach the projection. Keep the input and workspace disjoint and
    live until queued work completes, including after partial submission.

    Parameters:
        A: Type of the launch operands.
        P: Predicate that decides which items to keep.
        F: Projection applied only to retained items.
        build: Construct the predicate and projection from the launch operands.
        dtype: Source scalar type.
        result: Output scalar type.
        L: Layout of the rank-one source.
        o: Origin of the input storage.
        E: Input tensor engine.

    Args:
        ctx: MAX context for the stream that owns all operands.
        source: Nonempty tile to filter in input order.
        args: Launch operands for the predicate and projection.
        workspace: Disjoint storage for the count, matching values and temporary work.

    Raises:
        Error: The device, dimensions or storage are incompatible, or MAX cannot queue the work.
    """
    comptime B = _TensorBinding[dtype, L, o, E]
    workspace._enqueue[B, A, P, F, build](ctx, source, args, Int(source.dim[0]()))
