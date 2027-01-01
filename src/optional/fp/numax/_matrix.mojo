"""Bind matrix coordinates before borrowing a linear row-major view."""

from numax.core import TensorLike, is_row_major
from numax.core.rowwise import sum_axis as _sum_axis
from numax.core.tensor import Dynamic, empty_dyn
from ._placement import _layout, _shape


def _matrix[*Xs: TensorLike](axis: Int, *inputs: *Xs) raises -> Tuple[Int, Int]:
    comptime assert Xs[0].rank == 2, "expected a matrix"
    if axis != 0 and axis != 1:
        raise Error("matrix axis must be 0 or 1")
    ref x = inputs[0]
    comptime for i in range(Xs.length):
        comptime if i:
            _shape(x, inputs[i])
        _layout[False](inputs[i])
    return (x.dim_at(1 - axis), x.dim_at(axis))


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
