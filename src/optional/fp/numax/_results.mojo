"""Store local scalar products as separate resident vectors."""

from fp.arrays._terminals import _Conditional, _Payload, _flag
from fp.data._result import _ResultType, Result, Ok, Err
from fp.callables._static import _ScalarFields
from fp.iteration._properties import _NativeScalar, _ScalarDType
from fp.iteration.consumers import Fold, _FormOf, _ResultForm
from std.builtin.rebind import downcast, rebind_var
from layout import TileTensor, TensorLayout, row_major
from std.utils.coord import Coord
from numax.core import Tensor
from ._placement import _Context, _linear


# Tile borrows carry the owners' origins through submission. A native
# Tuple of tiles is not DevicePassable on Mojo 1.3.
trait _Destination(_ScalarFields, TrivialRegisterPassable, ImplicitlyCopyable):
    comptime Value: Movable & Deinitable

    def put(self, i: Int, var value: Self.Value): ...


# Ordered scratch and prefix propagation must read values back.
# A finishing destination can remain write-only.
trait _Buffer(_Destination):
    def get(self, i: Int) -> Self.Value: ...


@fieldwise_init
struct _Cell[d: DType, L: TensorLayout, o: MutOrigin](_Buffer):
    comptime Value = Scalar[Self.d]
    var tile: TileTensor[Self.d, Self.L, Self.o]

    @inline(.always)
    def put(self, i: Int, var value: Self.Value):
        self.tile[i] = value

    @inline(.always)
    def get(self, i: Int) -> Self.Value:
        return self.tile[i]


@fieldwise_init
struct _Fields[A: _Buffer, B: _Buffer](_Buffer):
    comptime Value = Tuple[Self.A.Value, Self.B.Value]
    var left: Self.A
    var right: Self.B

    @inline(.always)
    def put(self, i: Int, var value: Self.Value):
        var (a, b) = value^
        self.left.put(i, a^)
        self.right.put(i, b^)

    @inline(.always)
    def get(self, i: Int) -> Self.Value:
        return (self.left.get(i), self.right.get(i))


comptime _Use = def[D: _Buffer](var D) raises


# Use the NuMax dynamic vector layout for an extent computed at binding
# time. A shape-preserving job can pass the original layout instead.
def _vector_layout(n: Int) -> type_of(row_major(Coord(Int64(0)))):
    return row_major(Coord(Int64(n)))


trait _Columns:
    comptime Value: Movable & Deinitable

    # Initialize inactive fields without evaluating any user projection.
    @staticmethod
    def blank() -> Self.Value: ...

    @staticmethod
    def first(x: Self.Output[type_of(_vector_layout(0))]) raises -> Self.Value: ...

    comptime Output[L: TensorLayout]: Movable & Deinitable
    comptime Out = Self.Output[type_of(_vector_layout(0))]

    @staticmethod
    def allocate[L: TensorLayout, K: _Use](ctx: _Context, layout: L, use: K) raises -> Self.Output[L]: ...


struct _Column[T: Movable & Deinitable](_Columns):
    comptime d = _ScalarDType[Self.T]
    comptime Output[L: TensorLayout] = Tensor[Self.d, L]

    comptime Value = Self.T

    @staticmethod
    def blank() -> Self.Value:
        return rebind_var[Self.T](Scalar[Self.d](0))

    @staticmethod
    def first(x: Self.Output[type_of(_vector_layout(0))]) raises -> Self.Value:
        return rebind_var[Self.T](x[0])

    @staticmethod
    def allocate[L: TensorLayout, K: _Use](ctx: _Context, layout: L, use: K) raises -> Self.Output[L]:
        comptime assert _NativeScalar[Self.T], "tensor results require native scalar leaves"
        var result = Tensor[Self.d, L](layout, ctx)
        use(_Cell(_linear(result)))
        return result^


# A pair of columns may have different shapes, as in final states and
# emissions. Both mutable origins must live through the last device use.
def _allocate_pair[
    L: TensorLayout, R: TensorLayout, K: def[X: _Buffer, Y: _Buffer](var X, var Y) raises,
    //, A: _Columns, B: _Columns,
](ctx: _Context, first: L, second: R, use: K) raises -> Tuple[A.Output[L], B.Output[R]]:
    var right = Optional[B.Output[R]]()

    def left[X: _Buffer](var a: X) raises {ref right, imm use, imm ctx, imm second}:
        def both[Y: _Buffer](var b: Y) raises {var a, imm use}:
            use(a, b)

        right = Optional(B.allocate(ctx, second, both))

    var result = A.allocate(ctx, first, left)
    return (result^, right.take())


struct _Product[A: _Columns, B: _Columns](_Columns):
    comptime Output[L: TensorLayout] = Tuple[Self.A.Output[L], Self.B.Output[L]]

    comptime Value = Tuple[Self.A.Value, Self.B.Value]

    @staticmethod
    def blank() -> Self.Value:
        return (Self.A.blank(), Self.B.blank())

    @staticmethod
    def first(x: Self.Output[type_of(_vector_layout(0))]) raises -> Self.Value:
        return (Self.A.first(x[0]), Self.B.first(x[1]))

    @staticmethod
    def allocate[L: TensorLayout, K: _Use](ctx: _Context, layout: L, use: K) raises -> Self.Output[L]:
        def fields[X: _Buffer, Y: _Buffer](var a: X, var b: Y) raises {imm use}:
            use(_Fields(a, b))

        return _allocate_pair[Self.A, Self.B](ctx, layout, layout, fields)


# The representation is chosen at the storage boundary. Keep the
# native sum type between callbacks and never inspect an inactive arm.
@fieldwise_init
struct _Arms[T: Movable & Deinitable, D: _Buffer](_Buffer):
    comptime Value = Self.T
    var columns: Self.D

    def put(self, i: Int, var value: Self.Value):
        comptime S = _Tagged[Self.T]
        comptime assert Self.D.Value == S.Fields.Value, "destination must match the projection"
        self.columns.put(i, rebind_var[Self.D.Value](S.pack(value^)))

    def get(self, i: Int) -> Self.Value:
        comptime S = _Tagged[Self.T]
        return S.unpack(rebind_var[S.Fields.Value](self.columns.get(i)))


struct _Tagged[T: Movable & Deinitable](_Columns):
    comptime Value = Self.T
    comptime result = conforms_to(Self.T, _ResultType)
    comptime A = _Payload[Self.T]
    comptime B = downcast[Self.T, _ResultType].Error if Self.result else Self.A
    comptime X = Scalar[_ScalarDType[Self.A]]
    comptime Y = Scalar[_ScalarDType[Self.B]]
    comptime Fields = _Product[
        _Column[Int32], _Product[_Column[Self.X], _Column[Self.Y]] if Self.result else _Column[Self.X]
    ]

    @staticmethod
    def blank() -> Self.Value:
        return Self.unpack(Self.Fields.blank())

    @staticmethod
    def pack(var value: Self.T) -> Self.Fields.Value:
        var a = Self.X(0)
        comptime if Self.result:
            var b = Self.Y(0)
            var r = rebind_var[Result[Self.X, Self.Y]](value^)
            var ok = r.is_ok()
            if ok:
                a = r^._take_ok()
            else:
                b = r^._take_err()
            return rebind_var[Self.Fields.Value]((_flag(ok), (a, b)))
        else:
            var v = rebind_var[Optional[Self.X]](value^)
            var present = Bool(v)
            if present:
                a = v.take()
            return rebind_var[Self.Fields.Value]((_flag(present), a))

    @staticmethod
    def unpack(var fields: Self.Fields.Value) -> Self.T:
        comptime if Self.result:
            var (ok, (a, b)) = rebind_var[Tuple[Int32, Tuple[Self.X, Self.Y]]](fields^)
            var r: Result[Self.X, Self.Y] = Ok(a) if ok != 0 else Err(b)
            return rebind_var[Self.T](r^)
        else:
            var (present, value) = rebind_var[Tuple[Int32, Self.X]](fields^)
            return rebind_var[Self.T](Optional(value) if present != 0 else Optional[Self.X]())

    # The device sees a binary product. Flatten only the public Result
    # columns so both arms retain their exact native dtype and layout.
    comptime Output[L: TensorLayout] = (
        Tuple[Tensor[.int32, L], _Column[Self.X].Output[L], _Column[Self.Y].Output[L]]
        if Self.result else Tuple[Tensor[.int32, L], _Column[Self.X].Output[L]]
    )

    @staticmethod
    def first(x: Self.Output[type_of(_vector_layout(0))]) raises -> Self.Value:
        comptime if Self.result:
            return Self.unpack(rebind_var[Self.Fields.Value]((x[0][0], (x[1][0], x[2][0]))))
        else:
            return Self.unpack(rebind_var[Self.Fields.Value]((x[0][0], x[1][0])))

    @staticmethod
    def allocate[L: TensorLayout, K: _Use](ctx: _Context, layout: L, use: K) raises -> Self.Output[L]:
        def columns[D: _Buffer](var dst: D) raises {imm use}:
            use(_Arms[Self.T, D](dst))

        var fields = Self.Fields.allocate(ctx, layout, columns)
        comptime if Self.result:
            comptime R = Tuple[Tensor[.int32, L], Tuple[_Column[Self.X].Output[L], _Column[Self.Y].Output[L]]]
            var (ok, (a, b)) = rebind_var[R](fields^)
            return rebind_var[Self.Output[L]]((ok^, a^, b^))
        else:
            return rebind_var[Self.Output[L]](fields^)


struct _Vectors(_ResultForm):
    comptime Leaf[T: Movable & Deinitable] = _Tagged[T] if _Conditional[T] else _Column[T]
    comptime Pair[A: AnyType, B: AnyType] = _Product[downcast[A, _Columns], downcast[B, _Columns]]


# Rows and variable-length groups use the consumer's own result tree.
comptime _FoldStorage[C: Fold] = downcast[_FormOf[C, _Vectors], _Columns]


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
    _Vectors.Leaf[T] if _NativeScalar[T] or _Conditional[T] else _PairOf[_Field[T, 0], _Field[T, 1]]
)


# Physical columns are ambiguous (Int32, T can be a pair or an Optional).
# The requested native type selects the same decoder for slots and seeds.
struct _Decode[T: Movable & Deinitable]:
    comptime result = conforms_to(Self.T, _ResultType)
    comptime Fields = _Tagged[Self.T].Fields.Value if _Conditional[Self.T] else _Storage[Self.T].Value

    @staticmethod
    def read[A: Movable & Deinitable, B: Movable & Deinitable](var a: A, var b: B) -> Self.T:
        comptime assert Tuple[A, B] == Self.Fields, "column dtypes must match the logical value"
        comptime if _Conditional[Self.T]:
            return _Tagged[Self.T].unpack(rebind_var[_Tagged[Self.T].Fields.Value]((a^, b^)))
        else:
            return rebind_var[Self.T]((a^, b^))
