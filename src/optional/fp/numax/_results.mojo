"""Store local scalar products as separate resident vectors."""

from fp.callables._static import _ScalarFields
from fp.iteration._properties import _NativeScalar, _ScalarDType
from fp.iteration.consumers import _ResultForm
from std.builtin.rebind import downcast
from layout import TileTensor, TensorLayout, row_major
from std.utils.coord import Coord
from numax.core import Tensor
from ._placement import _Context, _linear


# Tile borrows carry the owners' origins through submission. A native
# Tuple of tiles is not DevicePassable on Mojo 1.3.
trait _Destination(_ScalarFields, TrivialRegisterPassable, ImplicitlyCopyable):
    comptime Value: Movable & Deinitable

    def put(self, i: Int, var value: Self.Value): ...


@fieldwise_init
struct _Cell[d: DType, L: TensorLayout, o: MutOrigin](_Destination):
    comptime Value = Scalar[Self.d]
    var tile: TileTensor[Self.d, Self.L, Self.o]

    @inline(.always)
    def put(self, i: Int, var value: Self.Value):
        self.tile[i] = value


@fieldwise_init
struct _Fields[A: _Destination, B: _Destination](_Destination):
    comptime Value = Tuple[Self.A.Value, Self.B.Value]
    var left: Self.A
    var right: Self.B

    @inline(.always)
    def put(self, i: Int, var value: Self.Value):
        var (a, b) = value^
        self.left.put(i, a^)
        self.right.put(i, b^)


comptime _Use = def[D: _Destination](var D) raises


# Use the NuMax dynamic vector layout for an extent computed at binding
# time. A shape-preserving job can pass the original layout instead.
def _vector_layout(n: Int) -> type_of(row_major(Coord(Int64(0)))):
    return row_major(Coord(Int64(n)))


trait _Columns:
    comptime Output[L: TensorLayout]: Movable & Deinitable
    comptime Out = Self.Output[type_of(_vector_layout(0))]

    @staticmethod
    def allocate[L: TensorLayout, K: _Use](ctx: _Context, layout: L, use: K) raises -> Self.Output[L]: ...


struct _Column[T: Movable & Deinitable](_Columns):
    comptime d = _ScalarDType[Self.T]
    comptime Output[L: TensorLayout] = Tensor[Self.d, L]

    @staticmethod
    def allocate[L: TensorLayout, K: _Use](ctx: _Context, layout: L, use: K) raises -> Self.Output[L]:
        comptime assert _NativeScalar[Self.T], "tensor results require native scalar leaves"
        var result = Tensor[Self.d, L](layout, ctx)
        use(_Cell(_linear(result)))
        return result^


struct _Product[A: _Columns, B: _Columns](_Columns):
    comptime Output[L: TensorLayout] = Tuple[Self.A.Output[L], Self.B.Output[L]]

    @staticmethod
    def allocate[L: TensorLayout, K: _Use](ctx: _Context, layout: L, use: K) raises -> Self.Output[L]:
        # Each field has a distinct mutable origin. Pass both native
        # borrows to the launch before either owner leaves this scope.
        var right = Optional[Self.B.Output[L]]()

        def left[A: _Destination](var a: A) raises {ref right, imm use, imm ctx, imm layout}:
            def both[B: _Destination](var b: B) raises {var a, imm use}:
                use(_Fields(a, b))

            right = Optional(Self.B.allocate(ctx, layout, both))

        var first = Self.A.allocate(ctx, layout, left)
        return (first^, right.take())


struct _Vectors(_ResultForm):
    comptime Leaf[T: Movable & Deinitable] = _Column[T]
    comptime Pair[A: AnyType, B: AnyType] = _Product[downcast[A, _Columns], downcast[B, _Columns]]


# Known branches and opaque pair-valued callbacks use the same form.
# Only the tuple itself can name the elements of its native type pack.
comptime _PairOf[A: Movable & Deinitable, B: Movable & Deinitable] = _Vectors.Pair[
    _Vectors.Leaf[A], _Vectors.Leaf[B]
]


trait _PairResult:
    @staticmethod
    def _column_dtype[i: Int]() -> DType: ...


__extension Tuple(_PairResult):
    @staticmethod
    def _column_dtype[i: Int]() -> DType:
        comptime assert Self.Ts.length == 2, "mapped tensors require a scalar or a pair"
        comptime assert _NativeScalar[Self.Ts[i]], "mapped pairs require native scalar leaves"
        return _ScalarDType[Self.Ts[i]]


comptime _Field[T: AnyType, i: Int] = Scalar[downcast[T, _PairResult]._column_dtype[i]()]
comptime _Storage[T: Movable & Deinitable] = (
    _Vectors.Leaf[T] if _NativeScalar[T] else _PairOf[_Field[T, 0], _Field[T, 1]]
)
