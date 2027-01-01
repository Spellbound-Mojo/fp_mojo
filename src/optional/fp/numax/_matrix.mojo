"""Bind matrix coordinates before borrowing a linear row-major view."""

from numax.core import TensorLike, is_row_major
from numax.core.rowwise import sum_axis as _sum_axis
from numax.core.tensor import Dynamic, empty_dyn
from std.builtin.rebind import rebind_var
from fp.arrays._terminals import _width
from fp.callables._static import _ScalarFields
from fp.iteration._sources import _IndexedView
from ._placement import _layout, _shape, _Context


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


def _matrix[*Xs: TensorLike](axis: Int, *inputs: *Xs) raises -> _RowShape:
    comptime assert Xs[0].rank == 2, "expected a matrix"
    if axis != 0 and axis != 1:
        raise Error("matrix axis must be 0 or 1")
    ref x = inputs[0]
    comptime for i in range(Xs.length):
        comptime if i:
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


def _coordinates[X: TensorLike, Y: TensorLike](axis: Int, x: X, y: Y) raises -> _Coordinates:
    comptime assert Y.rank == 1, "axis broadcast requires a vector"
    var shape = _matrix(axis, x)
    if y.size() != shape.rows:
        raise Error("broadcast vector must match the retained matrix axis")
    return _Coordinates(Int64(x.size()), Int64(max(1, x.dim_at(1))), axis == 1)
