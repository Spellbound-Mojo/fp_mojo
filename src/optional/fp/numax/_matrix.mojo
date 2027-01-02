"""Bind contiguous tensor axes and adapt their numerical reductions."""

from numax.core import TensorLike, is_row_major
from layout import row_major, TileTensor
from layout.coord import DynamicCoord
from std.utils.numerics import inf, neg_inf
from fp.iteration.consumers import Fold, _StructuredFold, _ResultForm
from ._results import _vector_layout
from numax.core.rowwise import Welford, sum_axis as _sum_axis
from numax.core.tensor import Dynamic, empty_dyn, ones_dyn, ravel
from numax.stats.statistics import min as _min, max as _max, prod as _prod, mean as _mean, variance_axis as _moments
from std.builtin.rebind import rebind_var
from fp.arrays._terminals import _width
from fp._internal.levels import _MaxPositions
from fp.callables._static import _ScalarFields
from fp.iteration._sources import _IndexedView
from ._placement import _MetalBelow, _domain, _Context


@fieldwise_init
struct _RowOrder(_IndexedView, _ScalarFields, TrivialRegisterPassable, ImplicitlyCopyable):
    # Position in a logical sequence -> original flat input position.
    # Both a read and its emission must use exactly this permutation.
    comptime Element = Int
    var rows: Int64
    var width: Int64
    var inner: Int64

    def __len__(self) -> Int:
        return Int(self.rows * self.width)

    @inline(.always)
    def _read(self, i: Int) -> Int:
        # Move the visited dimension to the end of the logical order.
        # A sequence number encodes the coordinates on either side.
        if self.inner == 1:
            return i
        var sequence, offset = divmod(i, max(1, Int(self.width)))
        var outer, trailing = divmod(sequence, max(1, Int(self.inner)))
        return (outer * Int(self.width) + offset) * Int(self.inner) + trailing


struct _RowShape(ImplicitlyCopyable):
    var rows: Int
    var columns: Int
    var inner: Int

    # A vector's width depends on the bound view (including slices).
    # A matrix already knows it, even when there are no rows.
    def __init__(out self, rows: Int, columns: Int = -1, inner: Int = 1):
        self.rows = rows
        self.columns = columns
        self.inner = inner

    def order(self, width: Int) -> _RowOrder:
        return _RowOrder(Int64(self.rows), Int64(width), Int64(self.inner))

    def width(self, n: Int) raises -> Int:
        if self.columns >= 0:
            return self.columns
        return _width(n, self.rows)

    def ordered_width(self, n: Int) raises -> Int:
        var width = self.width(n)
        if n > _MaxPositions or self.rows > _MaxPositions:
            raise Error("ordered tensor exceeds the supported range")
        return width


def _shape_of[rank: Int](axis: Int, dims: _Dims[rank]) raises -> _RowShape:
    # Count the dimensions on either side separately. Dividing the
    # element count by the extent would lose the number of empty rows.
    comptime assert rank >= 2, "expected a matrix or higher-rank tensor"
    if axis < 0 or axis >= rank:
        comptime if rank == 2:
            raise Error("matrix axis must be 0 or 1")
        else:
            raise Error("axis outside tensor rank")
    var rows = 1
    var width = 0
    var inner = 1
    comptime for i in range(rank):
        var n = Int(dims[i].value())
        if i == axis:
            width = n
        else:
            if n and max(rows, inner) > Int.max // n:
                raise Error("axis result length overflows Int")
            rows *= n
            if i > axis:
                inner *= n
    return _RowShape(rows, width, inner)


def _sequences(axis: Int, tile: TileTensor) raises -> _RowShape:
    comptime rank = type_of(tile).LayoutType.rank
    var dims = _Dims[rank]()
    comptime for i in range(rank):
        dims[i] = rebind_var[_Dims[rank].Ts[i]](Int64(tile.dim[i]()))
    return _shape_of[rank](axis, dims)


def _matrix[broadcast: Bool, *Xs: TensorLike](axis: Int, *inputs: *Xs) raises -> _RowShape:
    _domain[broadcast](inputs[0], *inputs)
    return _sequences(axis, inputs[0].tile())


comptime _Dims[rank: Int] = DynamicCoord[.int64, rank]
comptime _RowLayout[rank: Int] = type_of(row_major(_Dims[rank]()))


def _dimensions[X: TensorLike](x: X) -> _Dims[X.rank]:
    var dims = _Dims[X.rank]()
    comptime for i in range(X.rank):
        dims[i] = rebind_var[_Dims[X.rank].Ts[i]](Int64(x.dim[i]()))
    return dims


def _row_layout[rank: Int](dims: _Dims[rank], n: Int) -> _RowLayout[rank]:
    # Vector slicing changes the extent. Multidimensional consumers
    # preserve every extent, including the positions of empty axes.
    comptime if rank == 1:
        return rebind_var[_RowLayout[rank]](_vector_layout(n))
    else:
        return row_major(dims)


# Only the final dimensions, base and strides cross the device boundary.
struct _Coordinates[rank: Int](_IndexedView, _ScalarFields):
    comptime Element = Int
    var dims: _Dims[Self.rank]
    var strides: _Dims[Self.rank]
    var size: Int64
    var base: Int64

    def __init__(out self, axes: List[Tuple[Int64, Int64]], base: Int64, size: Int64):
        self.base = base
        self.size = size
        self.dims = _Dims[Self.rank]()
        self.strides = _Dims[Self.rank]()
        comptime for i in range(Self.rank):
            comptime T = _Dims[Self.rank].Ts[i]
            self.dims[i] = rebind_var[T](axes[i][0])
            self.strides[i] = rebind_var[T](axes[i][1])

    def __len__(self) -> Int:
        return Int(self.size)

    @inline(.always)
    def _read(self, i: Int) -> Int:
        var index = i
        var offset = Int(self.base)
        comptime for i in range(Self.rank - 1, -1, -1):
            var (prefix, at) = divmod(index, Int(rebind_var[Int64](self.dims[i])))
            offset += at * Int(rebind_var[Int64](self.strides[i]))
            index = prefix
        return offset


# The guard owns access to a possibly partial projection. Neutral values
# belong to the numerical reduction and make no associativity claim.
def _factor[d: DType, op: StaticString](var value: Optional[Scalar[d]]) -> Scalar[d]:
    if value:
        return value.take()
    comptime if op == "min":
        return inf[d]()
    elif op == "max":
        return neg_inf[d]()
    else:
        return Scalar[d](1) if op == "prod" else Scalar[d](0)


# Membership changes the population, so neither zero padding nor dividing
# by the original extent gives the right moments. Use the ordinary guarded
# row fold with MAX's own state and expose only its scalar fields.
@fieldwise_init
struct _Online[d: DType](Fold, _StructuredFold):
    comptime Input = Scalar[Self.d]
    comptime Acc = Welford[Self.d, 1]
    comptime Out = Tuple[Self.Input, Self.Input]
    comptime _Form[M: _ResultForm] = M.Pair[M.Leaf[Self.Input], M.Leaf[Self.Input]]

    def start(mut self) -> Self.Acc:
        return Self.Acc()

    def step(mut self, var acc: Self.Acc, ref item: Self.Input) -> Self.Acc:
        acc.accumulate[Self.d, 1](item)
        return acc

    def finish(deinit self, var acc: Self.Acc) -> Self.Out:
        return (acc.mean, acc.M2)


def _online[d: DType]() -> _Online[d]:
    return _Online[d]()


def _variance[d: DType](var m2: Scalar[d], var divisor: Int32) -> Scalar[d]:
    return m2 / Scalar[d](divisor)


def _correct(var n: Int32, var ddof: Int32) -> Int32:
    return n - ddof


# A native Bool fixes tuple arity while the caller is type-checked.
# StaticString comparisons resolve later, during specialization.
comptime _Answer[paired: Bool, along: Bool, d: DType] = (
    Tuple[Dynamic[d, 1], Dynamic[d, 1]] if paired else Dynamic[d, 1] if along else Scalar[d]
)


# All FP axis consumers share the same flat sequence numbers. NuMax's
# statistic API returns its retained dimensions, unlike its tile sums.
def _axis_vector[X: TensorLike & Deinitable](var result: X) raises -> Dynamic[X.dtype, 1]:
    comptime if X.rank == 1:
        return rebind_var[Dynamic[X.dtype, 1]](result^)
    elif not X.LayoutType.all_dims_known:
        return rebind_var[Dynamic[X.dtype, 1]](ravel(result))
    else:
        comptime assert False, "expected dynamic axis results"


# Keep NuMax's public statistics layer for floating extrema. MAX alone
# uses finite identities, which lose a slice consisting only of +inf
# for minimum or -inf for maximum.
def _by_axis[op: StaticString, gpu: Bool, axis: Int, paired: Bool, X: TensorLike](
    x: X, ddof: Int,
) raises -> _Answer[paired, True, X.dtype]:
    comptime Out = _Answer[paired, True, X.dtype]
    comptime assert X.rank >= 2 and is_row_major[X]
    comptime assert X.dtype.is_floating_point() or (op == "sum" and X.dtype.is_integral())
    comptime assert axis >= 0 and axis < X.LayoutType.rank and X.LayoutType.rank > 1
    comptime if op == "sum":
        # The rowwise tile operation also accepts integral values and flags.
        var out = empty_dyn[X.dtype, 1](x.size() // x.dim_at(axis), ctx=x.context())
        _sum_axis[axis=axis, gpu=gpu](x.tile(), out.tile(), Optional(x.context()))
        return rebind_var[Out](out^)
    else:
        comptime assert X.dtype.is_floating_point()
        comptime if op == "min":
            return rebind_var[Out](_axis_vector(_min[axis=axis, gpu=gpu](x)))
        elif op == "max":
            return rebind_var[Out](_axis_vector(_max[axis=axis, gpu=gpu](x)))
        elif paired:
            var (means, variances) = _moments[axis=axis, gpu=gpu](x, ddof)
            return rebind_var[Out]((_axis_vector(means^), _axis_vector(variances^)))
        elif op == "mean":
            return rebind_var[Out](_axis_vector(_mean[axis=axis, gpu=gpu](x)))
        else:
            comptime assert op == "prod"
            return rebind_var[Out](_axis_vector(_prod[axis=axis, gpu=gpu](x)))


# Check the logical extent before projecting a resident intermediate.
def _check_statistic[op: StaticString, gpu: Bool, paired: Bool](shape: _RowShape, ddof: Int) raises:
    comptime if paired:
        comptime assert op == "mean"
        if ddof < 0 or (shape.rows and ddof >= shape.columns):
            raise Error("mean_variance requires 0 <= ddof < slice length")
    if shape.rows and shape.columns:
        comptime if op == "sum":
            comptime if _MetalBelow[gpu, 1]:
                raise Error("nonempty matrix sum on Metal requires at least -O1")
        else:
            comptime if _MetalBelow[gpu, 2]:
                raise Error("nonempty statistics on Metal require -O2 or -O3")


def _statistic[op: StaticString, along: Bool, gpu: Bool, paired: Bool, X: TensorLike](
    x: X, axis: Int, shape: _RowShape, ddof: Int,
) raises -> _Answer[paired, along, X.dtype]:
    comptime Out = _Answer[paired, along, X.dtype]
    comptime assert is_row_major[X]
    comptime assert X.dtype.is_floating_point() or (op == "sum" and X.dtype.is_integral()), "expected dense floating values"
    comptime if along:
        var output: Out
        if not shape.rows or not shape.columns:
            comptime if op == "prod":
                output = rebind_var[Out](ones_dyn[X.dtype, 1](shape.rows, ctx=x.context()))
            else:
                comptime if op != "sum":
                    if shape.rows:
                        raise Error("statistic requires nonempty slices")
                # NuMax initializes these slots to zero, the empty sum.
                var empty = empty_dyn[X.dtype, 1](shape.rows, ctx=x.context())
                comptime if paired:
                    output = rebind_var[Out]((empty^, empty_dyn[X.dtype, 1](0, ctx=x.context())))
                else:
                    output = rebind_var[Out](empty^)
            x.context().synchronize()
            return output^
        comptime for i in range(X.rank):
            if axis == i:
                output = rebind_var[Out](_by_axis[op, gpu, i, paired](x, ddof))
                x.context().synchronize()
                return output^
        raise Error("axis outside tensor rank")
    else:
        comptime assert X.dtype.is_floating_point(), "expected dense floating values"
        if not x.size():
            comptime if op == "prod":
                return rebind_var[Out](Scalar[X.dtype](1))
            else:
                raise Error("statistic requires nonempty slices")
        comptime if op == "min":
            return rebind_var[Out](_min[gpu=gpu](x))
        elif op == "max":
            return rebind_var[Out](_max[gpu=gpu](x))
        elif op == "mean":
            return rebind_var[Out](_mean[gpu=gpu](x))
        else:
            comptime assert op == "prod"
            return rebind_var[Out](_prod[gpu=gpu](x))
