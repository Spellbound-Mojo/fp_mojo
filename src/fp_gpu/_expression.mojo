"""Build a typed indexed view from launch operands without reading any positions."""

from layout import TileTensor, row_major, ImmTileTensor, MutTileTensor, TensorLayout
from layout.tensor_engine import TensorEngine
from max.gpu.host import DeviceContext, DeviceBuffer
from std.builtin.device_passable import DevicePassable
from std.builtin.rebind import downcast, rebind_var
from fp._internal.native_collections import _TrivialArrayElement
from fp.arrays._plan import _fits_axis
from fp.arrays._expression import ArrayBinding, _MapStage, _SelectionStages, _ZipStage
from fp.callables.protocols import Binary, Unary
from fp.functions.tupled import Tupled, tupled
from fp.iteration._selection import _Guarded
from fp.iteration._views import _Stride, _window, _apply_independent
from fp.iteration._evaluation import _Evaluation
from _fp_gpu._binding import _DeviceBinding, _ValidPrefix, _TensorBinding, _MapOperands, _LaunchPair
from _fp_gpu._batch import _Axis, _OnAxis, _ProductBinding, _ZipBinding
from _fp_gpu._value_codec import _ValueCodec
from _fp_gpu._materialize import _enqueue_into
from .arrays import CompactWorkspace, _Submitted


comptime _Stage[B: _DeviceBinding, A: DevicePassable & Copyable & Deinitable,
                F: Unary, build: def(A) thin -> F] = _MapOperands[
    B, A, F, F.Out, build, _apply_independent[B.View.Element, F]
]


struct TensorExpr[B: _DeviceBinding](ArrayBinding, Copyable):
    """Retain immutable tensor descriptors, independent stages and logical extent.

    Keep the referenced owners live and immutable until every queued use
    completes. Building and transforming a description never submits work.
    """
    comptime _Source = Self.B
    comptime Element = Self.B.View.Element
    comptime Sliced = TensorExpr[_OnAxis[Self.B, False]]
    comptime Mapped[F: Unary] = TensorExpr[_Stage[Self.B, _Arg[F], F, _capture[F]]]
    comptime Zipped[R: ArrayBinding, F: Binary] = TensorExpr[_Stage[
        _ProductBinding[Self.B, downcast[R._Source, _DeviceBinding]], _Arg[F], Tupled[F], _tupled[F]
    ]]
    comptime Selected[P: Unary & Copyable, F: Unary & Copyable] = TensorSelection[Self.B, P, F]
    var _args: Self.B.Args
    var _size: Int

    def __init__(out self, var operands: Self.B.Args, length: Int):
        self._args = operands^
        self._size = length

    def __len__(self) -> Int:
        return self._size

    def _take(deinit self) -> Self.B.Args:
        return self._args^

    @staticmethod
    def _domain(length: Int, start: Int, stop: Int, step: Int) raises -> _Stride:
        var domain = _window(length, start, stop, step)
        if not _fits_axis(max(stop, step)):
            raise Error("device slice exceeds native index range")
        return domain^

    def slice(deinit self, start: Int, stop: Int, step: Int = 1) raises -> TensorExpr[
        _OnAxis[Self.B, False]
    ]:
        """Restrict this domain to a checked half-open interval."""
        var domain = Self._domain(self._size, start, stop, step)
        comptime Axis = _OnAxis[Self.B, False]
        var axis = _Axis(Int32(start), Int32(stop), Int32(step))
        return TensorExpr[Axis](Axis.Args(self._args^, axis), len(domain))

    def map[A: DevicePassable & Copyable & Deinitable, F: Unary, build: def(A) thin -> F](
        deinit self, var args: A,
    ) -> TensorExpr[_Stage[Self.B, A, F, build]] where (
        F.Arg == Self.Element and F.Error == Never
    ):
        """Build a pure total unary operation from explicit launch parameters."""
        comptime M = _Stage[Self.B, A, F, build]
        var n = self._size
        return TensorExpr[M](M.Args(self._args^, args^), n)

    def zip_with[
        R: _DeviceBinding, //, T: Movable & Deinitable,
        apply: def(var Self.Element, var R.View.Element) thin -> T,
    ](deinit self, var other: TensorExpr[R]) -> TensorExpr[_ZipBinding[Self.B, R, T, apply]]:
        """Read corresponding positions through the shorter domain."""
        return _zip[Self.B, R, T, apply](self^, other^)

    def pair[R: _DeviceBinding](
        deinit self, var other: TensorExpr[R],
    ) -> TensorExpr[_ProductBinding[Self.B, R]]:
        """Construct a native product. Nested pairs accept nested split stages."""
        from fp.iteration._views import _pair_fields
        return self^.zip_with[
            Tuple[Self.Element, R.View.Element], _pair_fields[Self.Element, R.View.Element]
        ](other^)

    def enqueue_rows[C: _ValueCodec, L: TensorLayout, E: TensorEngine](
        self, ctx: DeviceContext, output: MutTileTensor[C.Word, L, _, Engine=E],
    ) raises:
        """Write structured values in the field order of the selected encoding."""
        _enqueue_into[Self.B, C=C](ctx, self._args, output, self._size)

    def enqueue_into[dtype: DType, L: TensorLayout, E: TensorEngine](
        self, ctx: DeviceContext, output: MutTileTensor[dtype, L, _, Engine=E],
    ) raises:
        """Submit one dense logical output per position, disjoint from all inputs."""
        _enqueue_into[Self.B](ctx, self._args, output, self._size)

    def prepare[
        uses: Int, expensive: Bool, dtype: DType, L: TensorLayout, o: MutOrigin, E: TensorEngine,
    ](
        deinit self, ctx: DeviceContext, storage: MutTileTensor[dtype, L, o, Engine=E],
    ) raises -> TensorExpr[
        _TensorBinding[dtype, L, origin_of(o), E] if _Evaluation[uses, expensive].Store else Self.B
    ]:
        """Stage costly repeated work in caller storage on this stream.

        A single traversal or a cheap operation continues with the original
        expression. The staged path retains only the initialized prefix.
        """
        comptime Plan = _Evaluation[uses, expensive]
        comptime Ready = TensorExpr[
            _TensorBinding[dtype, L, origin_of(o), E] if Plan.Store else Self.B
        ]
        comptime assert storage.flat_rank == 1 and Self.Element == Scalar[dtype]
        var plan = Plan(len(self))
        plan.validate(Int(storage.dim[0]()))
        comptime if Plan.Store:
            self.enqueue_into(ctx, storage)
            return rebind_var[Ready](resident(storage.as_imm())._prefix(plan.length))
        else:
            return rebind_var[Ready](self^)

    def _prefix(deinit self, n: Int) -> Self:
        return Self(self._args^, n)

    def enqueue_compact[
        A: DevicePassable & Copyable & Deinitable, P: Unary & Copyable, F: Unary & Copyable,
        build: def(A) thin -> Tuple[P, F], dtype: DType, result: DType,
    ](self, ctx: DeviceContext, args: A, mut work: CompactWorkspace[dtype, result]) raises:
        """Submit a stable selection. Only matching values reach the projection."""
        work._enqueue[Self.B, A, P, F, build](ctx, self._args, args, self._size)


    def _map[F: Unary](deinit self, var stage: F) -> Self.Mapped[F]:
        comptime assert _MapStage[Self, F], "map requires a matching non-raising stage"
        return self^.map[_Arg[F], F, _capture[F]](_operand(stage^))

    def _zip_with[R: ArrayBinding, F: Binary](
        deinit self, var other: R, var stage: F,
    ) -> Self.Zipped[R, F]:
        comptime assert _ZipStage[Self, R, F], "zip_with requires a matching non-raising stage"
        comptime W = downcast[R._Source, _DeviceBinding]
        comptime assert R == TensorExpr[W] and W.View.Element == F.Second
        return _map_pair(self^.pair(rebind_var[TensorExpr[W]](other^)), stage^)

    def _select[P: Unary & Copyable, F: Unary & Copyable](
        deinit self, var predicate: P, var projection: F,
    ) -> Self.Selected[P, F]:
        comptime assert _SelectionStages[Self, P, F], "select requires matching non-raising stages"
        comptime Rule = _Guarded[P, F]
        comptime assert Self.Element == Scalar[Rule.Input] and F.Out == Scalar[Rule.Output]
        var stages = _Operands[P, F](_operand(predicate^), _operand(projection^))
        return Self.Selected[P, F](self^, stages^)


def _zip[L: _DeviceBinding, R: _DeviceBinding, T: Movable & Deinitable,
         apply: def(var L.View.Element, var R.View.Element) thin -> T](
    var left: TensorExpr[L], var right: TensorExpr[R],
) -> TensorExpr[_ZipBinding[L, R, T, apply]]:
    # Batch lifting preserves element types. Pass both binding types
    # explicitly so callback inference cannot recover a pre-lift operand.
    comptime Z = _ZipBinding[L, R, T, apply]
    var n = min(len(left), len(right))
    return TensorExpr[Z](Z.Args(left^._take(), right^._take()), n)


def _tile[dtype: DType, L: TensorLayout, o: ImmOrigin, E: TensorEngine](
    source: ImmTileTensor[dtype, L, o, Engine=E]
) -> TensorExpr[_TensorBinding[dtype, L, o, E]]:
    comptime assert source.flat_rank == 1
    return TensorExpr[_TensorBinding[dtype, L, o, E]](source.copy(), Int(source.dim[0]()))


def resident[dtype: DType, L: TensorLayout, o: ImmOrigin, E: TensorEngine](
    source: ImmTileTensor[dtype, L, o, Engine=E]
) -> TensorExpr[_TensorBinding[dtype, L, o, E]]:
    """Borrow a rank-one tile without copying its elements."""
    return _tile(source)


# Only the MAX binding needs a native launch representation. Stored stages
# move into the descriptor. MAX encodes each field, even when device_type is
# Self. Rebuilding a stage from borrowed device arguments must be unobservable.
comptime _Arg[F: AnyType] = downcast[F, DevicePassable & Copyable & Deinitable]


def _can_encode[F: Movable & Deinitable]() -> Bool:
    comptime if conforms_to(F, DevicePassable) and _TrivialArrayElement[F]:
        return F == _Arg[F].device_type
    else:
        return False


def _operand[F: Movable & Deinitable](var stage: F) -> _Arg[F]:
    comptime assert conforms_to(F, DevicePassable), "stored tensor stages must be DevicePassable"
    comptime assert _can_encode[F](), (
        "stored tensor stages must be trivially copyable and destructible with device_type == Self"
    )
    return rebind_var[_Arg[F]](stage^)


def _capture[F: Movable & Deinitable](stage: _Arg[F]) -> F:
    return rebind_var[F](stage.copy())


def _tupled[F: Binary](stage: _Arg[F]) -> Tupled[F]:
    return tupled(_capture[F](stage))


def _map_pair[B: _DeviceBinding, F: Binary](
    var pairs: TensorExpr[B], var stage: F,
) -> TensorExpr[_Stage[B, _Arg[F], Tupled[F], _tupled[F]]]:
    # The typed pair binding makes the tuple equality visible to Mojo
    # across the associated View and Tupled aliases.
    comptime assert Tupled[F].Arg == B.View.Element and Tupled[F].Error == Never
    return pairs^.map[_Arg[F], Tupled[F], _tupled[F]](_operand(stage^))


comptime _Operands[P: Unary, F: Unary] = _LaunchPair[_Arg[P], _Arg[F]]


def _stages[P: Unary & Copyable, F: Unary & Copyable](
    args: _Operands[P, F],
) -> Tuple[P, F]:
    return (_capture[P](args.first), _capture[F](args.second))


@fieldwise_init
struct TensorSelection[B: _DeviceBinding, P: Unary & Copyable, F: Unary & Copyable](Movable):
    """A guarded job retaining native launch operands until submission."""
    comptime Rule = _Guarded[Self.P, Self.F]
    var _source: TensorExpr[Self.B]
    var _stages: _Operands[Self.P, Self.F]

    def enqueue_compact(
        self, ctx: DeviceContext, mut work: CompactWorkspace[Self.Rule.Input, Self.Rule.Output],
    ) raises:
        """Queue stable compaction. Keep all buffer owners alive through completion."""
        self._source.enqueue_compact[
            _Operands[Self.P, Self.F], Self.P, Self.F, _stages[Self.P, Self.F]
        ](ctx, self._stages, work)


# Mojo 1.3 resolves all overloads together in type_of. Keep native
# constructors private so resident's result types never refer to themselves.
def _vector[dtype: DType](
    buffer: DeviceBuffer[dtype],
) -> type_of(_tile(TileTensor(buffer, row_major(len(buffer))).as_imm())):
    return _tile(TileTensor(buffer, row_major(len(buffer))).as_imm())


def resident[dtype: DType](
    buffer: DeviceBuffer[dtype],
) -> type_of(_vector(buffer)):
    """Borrow a complete MAX buffer as a rank-one immutable input.

    Keep its owner unchanged and live on the submitting stream until finish.
    """
    return _vector(buffer)


def _live[dtype: DType, result: DType](
    work: CompactWorkspace[dtype, result],
) -> TensorExpr[_ValidPrefix[type_of(_vector(work.output())).B, type_of(_vector(work.count())).B]]:
    var values = _vector(work.output())
    var length = _vector(work.count())
    comptime Live = _ValidPrefix[type_of(values).B, type_of(length).B]
    var n = len(values)
    return TensorExpr[Live](Live.Args(values^._take(), length^._take()), n)


def resident[dtype: DType, result: DType](
    work: CompactWorkspace[dtype, result],
) -> type_of(_live(work)):
    """Borrow a queued compact result as capacity-many optional positions.

    Submit on the producer stream after a successful compaction. The
    count remains on that stream. Positions outside the live prefix
    yield None without reading output storage. Keep both buffers live
    and unchanged through completion, including after submission errors.
    """
    return _live(work)


def resident[dtype: DType, result: DType](
    pending: _Submitted[True, dtype, result],
) -> type_of(_live(pending._work)):
    """Borrow the live prefix as optional positions without a host wait."""
    return _live(pending._work)


def resident[dtype: DType, result: DType](
    pending: _Submitted[False, dtype, result],
) -> type_of(_vector(pending.count())):
    """Borrow the submitted count as a single device position."""
    return _vector(pending.count())
