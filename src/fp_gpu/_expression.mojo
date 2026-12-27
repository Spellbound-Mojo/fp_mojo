"""Build a typed indexed view from launch operands without reading any positions."""

from layout import ImmTileTensor, MutTileTensor, TensorLayout
from layout.tensor_engine import TensorEngine
from max.gpu.host import DeviceContext
from std.builtin.device_passable import DevicePassable
from std.builtin.rebind import rebind_var
from fp.callables.protocols import Unary
from fp.iteration._views import _window, _apply_independent
from fp.iteration._evaluation import _Evaluation
from _fp_gpu._binding import _DeviceBinding, _TensorBinding, _MapOperands
from _fp_gpu._batch import _Axis, _OnAxis, _ProductBinding, _ZipBinding
from _fp_gpu._value_codec import _ValueCodec
from _fp_gpu._materialize import _enqueue_into
from .arrays import CompactWorkspace


comptime _Stage[B: _DeviceBinding, A: DevicePassable & Copyable & Deinitable,
                F: Unary, build: def(A) thin -> F] = _MapOperands[
    B, A, F, F.Out, build, _apply_independent[B.View.Element, F]
]


struct TensorExpr[B: _DeviceBinding](Movable, Sized):
    """Retain immutable tensor descriptors, independent stages and logical extent.

    Keep the referenced owners live and immutable until every queued use
    completes. Building and transforming a description never submits work.
    """
    comptime Element = Self.B.View.Element
    var _args: Self.B.Args
    var _size: Int

    def __init__(out self, var operands: Self.B.Args, length: Int):
        self._args = operands^
        self._size = length

    def __len__(self) -> Int:
        return self._size

    def _take(deinit self) -> Self.B.Args:
        return self._args^

    def slice(deinit self, start: Int, stop: Int, step: Int = 1) raises -> TensorExpr[
        _OnAxis[Self.B, False]
    ]:
        """Restrict this domain to a checked half-open interval."""
        var domain = _window(self._size, start, stop, step)
        if stop > Int(Int32.max) or step > Int(Int32.max):
            raise Error("device slice exceeds native index range")
        comptime Axis = _OnAxis[Self.B, False]
        var axis = _Axis(Int32(start), Int32(stop), Int32(step))
        return TensorExpr[Axis](Axis.Args(self._args^, axis^), len(domain))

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
            return rebind_var[Ready](tensor(storage.as_imm())._prefix(plan.length))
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


def _zip[L: _DeviceBinding, R: _DeviceBinding, T: Movable & Deinitable,
         apply: def(var L.View.Element, var R.View.Element) thin -> T](
    var left: TensorExpr[L], var right: TensorExpr[R],
) -> TensorExpr[_ZipBinding[L, R, T, apply]]:
    # Batch lifting preserves element types. Pass both binding types
    # explicitly so callback inference cannot recover a pre-lift operand.
    comptime Z = _ZipBinding[L, R, T, apply]
    var n = min(len(left), len(right))
    return TensorExpr[Z](Z.Args(left^._take(), right^._take()), n)


def tensor[dtype: DType, L: TensorLayout, o: ImmOrigin, E: TensorEngine](
    source: ImmTileTensor[dtype, L, o, Engine=E]
) -> TensorExpr[_TensorBinding[dtype, L, o, E]]:
    """Borrow a rank-one tensor without copying its elements."""
    comptime assert source.flat_rank == 1
    return TensorExpr[_TensorBinding[dtype, L, o, E]](source.copy(), Int(source.dim[0]()))
