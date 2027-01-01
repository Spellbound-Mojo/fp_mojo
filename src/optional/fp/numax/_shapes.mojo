"""Shape-changing reads with validated extents and owned result storage."""

from fp.arrays._jobs import Plan
from fp.arrays._plan import _Node, _Input
from fp.iteration._sources import _check_slice, _IndexedView
from fp.iteration._views import _Reindexed
from numax.core import Tensor, TensorLike
from numax.core.tensor import Dynamic, slice as _slice
from std.builtin.rebind import rebind_var
from ._binding import _Inputs, _run
from ._placement import _Context, _domain, _execute, _on_host
from ._matrix import _matrix, _RowShape
from layout import row_major
from std.utils.coord import Coord
from ._results import _Storage
from ._read import _dense, _materialize
from ._targets import _render


@fieldwise_init
struct _Reshape[N: _Node, transpose: Bool]:
    var node: Self.N
    comptime Out[*Xs: TensorLike] = Dynamic[_Inputs[*Xs].Result[Self.N], 2 if Self.transpose else 1]

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Self.Out[*Xs]:
        """Complete an owned transpose or row-major vector on the input context."""
        comptime Out = Self.Out[*Xs]
        var shape = _RowShape(1)
        comptime if Self.transpose:
            comptime assert Xs[0].rank == 2, "expected a matrix"
            shape = _matrix[Self.N._across[1]](0, *inputs)
        else:
            _domain[Self.N._across[1]](inputs[0], *inputs)

        def consume[gpu: Bool, V: _IndexedView & Copyable](
            ctx: _Context, view: V,
        ) raises {imm shape} -> Out:
            comptime if Self.transpose:
                # Column order is already the row-major order of the transpose.
                var columns = _Reindexed(view.copy(), shape.order(shape.columns))
                var layout = row_major(Coord(Int64(shape.rows), Int64(shape.columns)))
                return rebind_var[Out](_materialize[gpu, _Storage[V.Element]](ctx, columns, layout))
            else:
                return rebind_var[Out](_dense[gpu](ctx, view))

        return _run[True](self.node, consume, *inputs)


@fieldwise_init
struct _AxisSlice[N: _Node]:
    var plan: Plan[Self.N]
    var start: Int
    var stop: Int
    var axis: Int

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Dynamic[_Inputs[*Xs].Result[Self.N], Xs[0].rank]:
        """Copy a checked half-open interval along one axis of a dense tensor."""
        comptime rank = Xs[0].rank
        comptime d = _Inputs[*Xs].Result[Self.N]
        comptime Out = Dynamic[d, rank]
        comptime assert rank > 1, "use the vector slice for rank one"
        comptime assert Self.N._pointwise, "multidimensional jobs must preserve positions"
        _domain[Self.N._across[1]](inputs[0], *inputs)
        if self.axis < 0 or self.axis >= rank:
            raise Error("slice axis outside tensor rank")
        _check_slice(inputs[0].dim_at(self.axis), self.start, self.stop, 1)
        var starts = List[Int](length=rank, fill=0)
        var stops = List[Int](capacity=rank)
        for i in range(rank):
            stops.append(inputs[0].dim_at(i))
        starts[self.axis] = self.start
        stops[self.axis] = self.stop

        def launch[gpu: Bool]() raises {imm} -> Out:
            var result: Out
            comptime if Self.N == _Input[0] and Xs.length == 1:
                result = rebind_var[Out](_slice[gpu=gpu](inputs[0], starts, stops))
            else:
                var values = rebind_var[Tensor[d, Xs[0].LayoutType]](_render(self.plan, *inputs))
                result = rebind_var[Out](_slice[gpu=gpu](values, starts, stops))
            inputs[0].context().synchronize()
            return result^

        return _execute(_on_host(*inputs), launch)
