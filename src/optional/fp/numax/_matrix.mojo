"""Bind matrix coordinates before borrowing a linear row-major view."""

from numax.core import TensorLike, is_row_major
from numax.core.rowwise import sum_axis as _sum_axis
from numax.core.tensor import Dynamic, empty_dyn, ones_dyn
from numax.stats.statistics import min as _min, max as _max, prod as _prod, mean as _mean, variance_axis as _moments
from std.builtin.rebind import rebind_var
from fp.arrays._terminals import _width
from fp._internal.levels import _MaxPositions
from fp.callables._static import _ScalarFields
from fp.iteration._sources import _IndexedView
from ._placement import _MetalBelow, _layout, _shape, _Context


@fieldwise_init
struct _RowShape(ImplicitlyCopyable):
    var rows: Int
    var columns: Int

    # A vector's width depends on the bound view (including slices).
    # A matrix already knows it, even when there are no rows.
    def __init__(out self, rows: Int):
        self.rows = rows
        self.columns = -1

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
    comptime for i in range(Xs.length):
        comptime if broadcast and i == 1:
            comptime assert Xs[i].rank == 1, "axis broadcast requires a vector"
        elif i:
            _shape(x, inputs[i])
        _layout[False](inputs[i])
    return _RowShape(x.dim_at(1 - axis), x.dim_at(axis))


def _axis_total[X: TensorLike, //, gpu: Bool](
    x: X, axis: Int, rows: Int, width: Int,
) raises -> Dynamic[X.dtype, 1]:
    comptime assert X.dtype.is_floating_point() or X.dtype.is_integral()
    # NuMax takes a static axis and requires a row-major tile at that rank.
    comptime assert is_row_major[X] and 1 < X.LayoutType.rank and 0 < X.LayoutType.rank
    var ctx = x.context()
    # NuMax zero-initializes, including the identity for empty slices.
    var out = empty_dyn[X.dtype, 1](rows, ctx=ctx)
    if rows and width:
        if axis == 0:
            _sum_axis[axis=0, gpu=gpu](x.tile(), out.tile(), Optional(ctx))
        else:
            _sum_axis[axis=1, gpu=gpu](x.tile(), out.tile(), Optional(ctx))
    ctx.synchronize()
    return out^


comptime _RowValues[d: DType, matrix: Bool] = Dynamic[d, 2 if matrix else 1]


def _row_buffer[d: DType, matrix: Bool](
    ctx: _Context, rows: Int, width: Int,
) raises -> _RowValues[d, matrix]:
    comptime Out = _RowValues[d, matrix]
    comptime if matrix:
        return rebind_var[Out](empty_dyn[d, 2](rows, width, ctx=ctx))
    else:
        return rebind_var[Out](empty_dyn[d, 1](rows * width, ctx=ctx))


@fieldwise_init
struct _Coordinates(_IndexedView, _ScalarFields):
    # The matrix is contiguous. Only the coordinate left after reducing
    # the specified axis indexes the right vector.
    comptime Element = Int
    var size: Int64
    var width: Int64
    var per_row: Bool

    def __len__(self) -> Int:
        return Int(self.size)

    @inline(.always)
    def _read(self, index: Int) -> Int:
        return index // Int(self.width) if self.per_row else index % Int(self.width)


def _coordinates(axis: Int, rows: Int, columns: Int, size: Int) raises -> _Coordinates:
    _check_axis(axis)
    if size != (rows if axis == 1 else columns):
        raise Error("broadcast vector must match the retained matrix axis")
    return _Coordinates(Int64(rows * columns), Int64(max(1, columns)), axis == 1)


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
    comptime assert X.rank == 2 and is_row_major[X] and X.dtype.is_floating_point()
    comptime assert axis >= 0 and axis < X.LayoutType.rank and X.LayoutType.rank > 1 and X.LayoutType.rank == 2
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
    comptime if op == "sum":
        # The typed matrix sum also admits exact integral inputs.
        return rebind_var[Out](_axis_total[gpu](x, axis, shape.rows, shape.columns))
    else:
        comptime assert is_row_major[X] and X.dtype.is_floating_point(), "expected dense floating values"
        comptime if not along and op != "prod":
            if shape.rows and not x.size():
                raise Error("statistic requires nonempty slices")
        comptime if along:
            var output: Out
            if not shape.rows:
                var empty = empty_dyn[X.dtype, 1](0, ctx=x.context())
                comptime if paired:
                    output = rebind_var[Out]((empty^, empty_dyn[X.dtype, 1](0, ctx=x.context())))
                else:
                    output = rebind_var[Out](empty^)
            elif not shape.columns:
                comptime if op == "prod":
                    output = rebind_var[Out](ones_dyn[X.dtype, 1](shape.rows, ctx=x.context()))
                else:
                    raise Error("statistic requires nonempty slices")
            elif axis == 0:
                output = rebind_var[Out](_by_axis[op, gpu, 0, paired](x, ddof))
            else:
                output = rebind_var[Out](_by_axis[op, gpu, 1, paired](x, ddof))
            x.context().synchronize()
            return rebind_var[Out](output^)
        else:
            comptime if op == "min":
                return rebind_var[Out](_min[gpu=gpu](x))
            elif op == "max":
                return rebind_var[Out](_max[gpu=gpu](x))
            elif op == "mean":
                return rebind_var[Out](_mean[gpu=gpu](x))
            else:
                comptime assert op == "prod"
                if not x.size():
                    return rebind_var[Out](Scalar[X.dtype](1))
                return rebind_var[Out](_prod[gpu=gpu](x))
