"""Store local scalar products as separate resident vectors."""

from fp.callables._static import _ScalarFields
from fp.iteration._properties import _NativeScalar, _ScalarDType
from fp.iteration.consumers import _ResultForm
from std.builtin.rebind import downcast
from layout import TileTensor, TensorLayout
from numax.core.tensor import Dynamic, empty_dyn
from ._placement import _Context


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


trait _Columns:
    comptime Out: Movable & Deinitable

    @staticmethod
    def allocate[K: _Use](ctx: _Context, n: Int, use: K) raises -> Self.Out: ...


struct _Column[T: Movable & Deinitable](_Columns):
    comptime d = _ScalarDType[Self.T]
    comptime Out = Dynamic[Self.d, 1]

    @staticmethod
    def allocate[K: _Use](ctx: _Context, n: Int, use: K) raises -> Self.Out:
        comptime assert _NativeScalar[Self.T], "tensor results require native scalar leaves"
        var result = empty_dyn[Self.d, 1](n, ctx=ctx)
        use(_Cell(result.tile()))
        return result^


struct _Product[A: _Columns, B: _Columns](_Columns):
    comptime Out = Tuple[Self.A.Out, Self.B.Out]

    @staticmethod
    def allocate[K: _Use](ctx: _Context, n: Int, use: K) raises -> Self.Out:
        # Each field has a distinct mutable origin. Pass both native
        # borrows to the launch before either owner leaves this scope.
        var right = Optional[Self.B.Out]()

        def left[A: _Destination](var a: A) raises {ref right, imm use, imm ctx, var n}:
            def both[B: _Destination](var b: B) raises {var a, imm use}:
                use(_Fields(a, b))

            right = Optional(Self.B.allocate(ctx, n, both))

        var first = Self.A.allocate(ctx, n, left)
        return (first^, right.take())


struct _Vectors(_ResultForm):
    comptime Leaf[T: Movable & Deinitable] = _Column[T]
    comptime Pair[A: AnyType, B: AnyType] = _Product[downcast[A, _Columns], downcast[B, _Columns]]
