"""Bind matrix coordinates before borrowing a linear row-major view."""

from numax.core import TensorLike, is_row_major
from layout import row_major
from std.utils.coord import Coord
from ._results import _vector_layout
from numax.core.rowwise import sum_axis as _sum_axis
from numax.core.tensor import Dynamic, empty_dyn, ones_dyn
from numax.stats.statistics import min as _min, max as _max, prod as _prod, mean as _mean, variance_axis as _moments
from std.builtin.rebind import rebind_var
from fp.arrays._terminals import _width
from fp._internal.levels import _MaxPositions
from fp.callables._static import _ScalarFields
from fp.iteration._sources import _IndexedView
from ._placement import _MetalBelow, _domain, _Context


@fieldwise_init
struct _RowOrder(_IndexedView, _ScalarFields, TrivialRegisterPassable, ImplicitlyCopyable):
    # Position in a logical sequence -> original flat matrix position.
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

    @inline(.always)
    def retained(self, i: Int) -> Int:
        var block, trailing = divmod(i, max(1, Int(self.inner)))
        return (block // max(1, Int(self.width))) * Int(self.inner) + trailing


struct _RowShape(ImplicitlyCopyable):
    var rows: Int
    var columns: Int
    var axis: Int

    # A vector's width depends on the bound view (including slices).
    # A matrix already knows it, even when there are no rows.
    def __init__(out self, rows: Int, columns: Int = -1, axis: Int = 1):
        self.rows = rows
        self.columns = columns
        self.axis = axis

    def order(self, width: Int) -> _RowOrder:
        return _RowOrder(Int64(self.rows), Int64(width), Int64(self.rows if self.axis == 0 else 1))

    def width(self, n: Int) raises -> Int:
        if self.columns >= 0:
            return self.columns
        return _width(n, self.rows)

    def ordered_width(self, n: Int) raises -> Int:
        var width = self.width(n)
        if n > _MaxPositions or self.rows > _MaxPositions:
            raise Error("ordered tensor exceeds the supported range")
        return width


def _check_axis(axis: Int) raises:
    if axis != 0 and axis != 1:
        raise Error("matrix axis must be 0 or 1")


def _matrix[broadcast: Bool, *Xs: TensorLike](axis: Int, *inputs: *Xs) raises -> _RowShape:
    comptime assert Xs[0].rank == 2, "expected a matrix"
    _check_axis(axis)
    ref x = inputs[0]
    _domain[broadcast](x, *inputs)
    return _RowShape(x.dim_at(1 - axis), x.dim_at(axis), axis)


comptime _RowValues[d: DType, matrix: Bool] = Dynamic[d, 2 if matrix else 1]


comptime _RowLayout[matrix: Bool] = (
    type_of(row_major(Coord(Int64(0), Int64(0)))) if matrix else type_of(_vector_layout(0))
)


def _row_layout[matrix: Bool](shape: _RowShape, width: Int) -> _RowLayout[matrix]:
    var rows = shape.rows
    comptime if matrix:
        var dims = Coord(Int64(rows), Int64(width))
        if shape.axis == 0:
            dims = Coord(Int64(width), Int64(rows))
        return rebind_var[_RowLayout[matrix]](row_major(dims))
    else:
        return rebind_var[_RowLayout[matrix]](_vector_layout(rows * width))


@fieldwise_init
struct _Coordinates(_IndexedView, _ScalarFields):
    # The matrix is contiguous. Only the coordinate left after reducing
    # the specified axis indexes the right vector.
    comptime Element = Int
    var order: _RowOrder

    def __len__(self) -> Int:
        return len(self.order)

    @inline(.always)
    def _read(self, index: Int) -> Int:
        return self.order.retained(index)


def _coordinates(axis: Int, rows: Int, columns: Int, size: Int) raises -> _Coordinates:
    _check_axis(axis)
    if size != (rows if axis == 1 else columns):
        raise Error("broadcast vector must match the retained matrix axis")
    return _Coordinates(_RowShape(size, axis=axis).order(columns if axis == 1 else rows))


# A native Bool fixes tuple arity while the caller is type-checked.
# StaticString comparisons resolve later, during specialization.
comptime _Answer[paired: Bool, along: Bool, d: DType] = (
    Tuple[Dynamic[d, 1], Dynamic[d, 1]] if paired else Dynamic[d, 1] if along else Scalar[d]
)


# Keep NuMax's public statistics layer for floating extrema. MAX alone
# uses finite identities, which lose a slice consisting only of +inf
# for minimum or -inf for maximum.
def _by_axis[op: StaticString, gpu: Bool, axis: Int, paired: Bool, X: TensorLike](
    x: X, ddof: Int,
) raises -> _Answer[paired, True, X.dtype]:
    comptime Out = _Answer[paired, True, X.dtype]
    comptime assert X.rank == 2 and is_row_major[X]
    comptime assert X.dtype.is_floating_point() or (op == "sum" and X.dtype.is_integral())
    comptime assert axis >= 0 and axis < X.LayoutType.rank and X.LayoutType.rank > 1 and X.LayoutType.rank == 2
    comptime if op == "sum":
        # The rowwise tile operation also accepts integral values and flags.
        var out = empty_dyn[X.dtype, 1](x.dim_at(1 - axis), ctx=x.context())
        _sum_axis[axis=axis, gpu=gpu](x.tile(), out.tile(), Optional(x.context()))
        return rebind_var[Out](out^)
    else:
        comptime assert X.dtype.is_floating_point()
        comptime if op == "min":
            return rebind_var[Out](_min[axis=axis, gpu=gpu](x))
        elif op == "max":
            return rebind_var[Out](_max[axis=axis, gpu=gpu](x))
        elif paired:
            return rebind_var[Out](_moments[axis=axis, gpu=gpu](x, ddof))
        elif op == "mean":
            return rebind_var[Out](_mean[axis=axis, gpu=gpu](x))
        else:
            comptime assert op == "prod"
            return rebind_var[Out](_prod[axis=axis, gpu=gpu](x))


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
        elif axis == 0:
            output = rebind_var[Out](_by_axis[op, gpu, 0, paired](x, ddof))
        else:
            output = rebind_var[Out](_by_axis[op, gpu, 1, paired](x, ddof))
        x.context().synchronize()
        return output^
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
