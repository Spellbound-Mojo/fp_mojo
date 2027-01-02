"""Shape-changing reads with validated extents and owned result storage."""

from fp.arrays._jobs import Plan
from fp.arrays._plan import _Node, _Input
from fp.iteration._sources import _check_slice, _IndexedView
from fp.iteration._views import _Reindexed, _Stride
from numax.core import Tensor, TensorLike
from numax.core.tensor import Dynamic, slice as _slice
from std.builtin.rebind import rebind_var
from ._binding import _Inputs, _run
from ._placement import _Context, _domain, _execute, _on_host
from ._matrix import _Dims, _dimensions
from fp.callables._static import _ScalarFields
from layout import row_major
from ._results import _Storage
from ._read import _dense, _materialize
from ._targets import _render


# NuMax 0.5's arbitrary permutation calls a host-only transpose. Keep
# the projection in the same independent read as the coordinate change.
struct _Permutation[rank: Int](_IndexedView, _ScalarFields):
    comptime Element = Int
    var dims: _Dims[Self.rank]
    var strides: _Dims[Self.rank]
    var size: Int64
    var base: Int64

    def __init__[X: TensorLike](out self, x: X, axes: List[Int], reverse: Bool) raises:
        if reverse:
            if axes[0] < 0 or axes[0] >= Self.rank:
                raise Error("axis outside tensor rank")
        elif len(axes) != Self.rank:
            raise Error("expected one entry per tensor axis")
        self.size = Int64(x.size())
        self.base = 0
        self.dims = _Dims[Self.rank]()
        self.strides = _Dims[Self.rank]()
        # Positions index the logical producer, even when a strided
        # source had to be gathered before its slot could be bound.
        var logical = row_major(_dimensions(x))
        var strides = List[Int64](capacity=Self.rank)
        comptime for i in range(Self.rank):
            strides.append(Int64(logical.stride[i]().value()))
        var seen = List[Bool](length=Self.rank, fill=False)
        comptime for i in range(Self.rank):
            var axis = i if reverse else axes[i]
            if axis < 0 or axis >= Self.rank or seen[axis]:
                raise Error("expected a permutation of tensor axes")
            seen[axis] = True
            comptime T = _Dims[Self.rank].Ts[i]
            self.dims[i] = rebind_var[T](Int64(x.dim_at(axis)))
            var stride = strides[axis]
            if reverse and axis == axes[0] and self.size and x.dim_at(axis) > 1:
                self.base = Int64(x.dim_at(axis) - 1) * stride
                stride = -stride
            self.strides[i] = rebind_var[T](stride)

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


@fieldwise_init
struct _Reshape[N: _Node, reorder: Bool, matrix_only: Bool = False, reverse: Bool = False]:
    var node: Self.N
    var axes: List[Int]
    comptime Out[*Xs: TensorLike] = Dynamic[_Inputs[*Xs].Result[Self.N], Xs[0].rank if Self.reorder else 1]

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Self.Out[*Xs]:
        """Complete an owned permutation or row-major vector on the input context."""
        comptime Out = Self.Out[*Xs]
        _domain[Self.N._across[1], gather=True](inputs[0], *inputs)
        comptime if Self.reverse and Xs[0].rank == 1:
            if self.axes[0] != 0:
                raise Error("axis outside tensor rank")

            def reverse[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises -> Out:
                # Use the bound logical length after slicing or zipping.
                # The source view already accounts for its physical stride.
                var positions = _Stride(len(view) - 1, len(view), -1)
                return rebind_var[Out](_dense[gpu](ctx, _Reindexed(view.copy(), positions^)))

            return _run[False](self.node, reverse, *inputs)
        elif Self.reorder:
            comptime assert not Self.matrix_only or Xs[0].rank == 2, "transpose requires a matrix"
            comptime assert Xs[0].rank >= 2, "permute requires a matrix or higher-rank tensor"
            var order = _Permutation[Xs[0].rank](inputs[0], self.axes, Self.reverse)

            def permute[gpu: Bool, V: _IndexedView & Copyable](
                ctx: _Context, view: V,
            ) raises {imm order} -> Out:
                var positions = _Reindexed(view.copy(), order.copy())
                return rebind_var[Out](_materialize[gpu, _Storage[V.Element]](ctx, positions, row_major(order.dims)))

            return _run[True, gather=True](self.node, permute, *inputs)
        else:
            def flatten[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises -> Out:
                return rebind_var[Out](_dense[gpu](ctx, view))

            return _run[True, gather=True](self.node, flatten, *inputs)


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
