"""Borrow tensor slots through the ordinary indexed expression."""

from fp.arrays import Indexed
from fp.arrays._execution import _Invocation, _Slot
from fp.arrays._terminals import _Result
from fp.arrays._expression import ArrayBinding
from fp.arrays._plan import _Node
from fp.callables._static import _ScalarFields
from fp.iteration._properties import _ScalarDType
from fp.iteration._sources import _IndexedView
from fp.iteration._views import _Reindexed
from ._matrix import _coordinates
from layout import ImmTileTensor, TensorLayout
from numax.core import TensorLike
from std.builtin.rebind import downcast, rebind_var
from ._placement import _Context, _execute, _on_host, _layout, _linear, _Linear


@fieldwise_init
struct _Tile[d: DType, L: TensorLayout, o: ImmOrigin](_IndexedView, _ScalarFields):
    comptime Element = Scalar[Self.d]
    var data: ImmTileTensor[Self.d, Self.L, Self.o]
    var size: Int64

    def __len__(self) -> Int:
        return Int(self.size)

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        return self.data[index]


def _tile[o: ImmOrigin, X: TensorLike](ref[o] x: X) -> _Tile[X.dtype, _Linear[X.LayoutType], o]:
    return _Tile(_linear(x), Int64(x.size()))


# Only result type inference uses a static origin. The reader itself is
# always constructed at the actual borrow of each argument below.
comptime _Template[X: TensorLike]: ArrayBinding & Copyable = Indexed[
    _Tile[X.dtype, _Linear[X.LayoutType], ImmStaticOrigin]
]


# _Slot already holds each borrowed descriptor inside its originating
# call. Passing a pack alongside a tile borrowed from it aliases on Mojo 1.3.
trait _Consumer(_Result):
    def apply[V: _IndexedView & Copyable](self, var view: V) raises -> Self.Out: ...


@fieldwise_init
struct _Use[R: Movable & Deinitable, K: def[V: _IndexedView & Copyable](var V) raises -> R](_Consumer):
    comptime Out = Self.R
    var consume: Self.K

    def apply[V: _IndexedView & Copyable](self, var view: V) raises -> Self.Out:
        return self.consume(view^)


@fieldwise_init
struct _Invoke(_Invocation):
    comptime Out[A: _Result] = A.Out

    def invoke[N: _Node, A: _Result, *Bs: ArrayBinding & Copyable](
        mut self, node: N, action: A, *bound: *Bs,
    ) raises -> Self.Out[A]:
        var binding = node._bind[*Bs](bound).into_binding()
        comptime B = N.Bound[*Bs]
        comptime V = downcast[B._Source, _IndexedView & Copyable]
        comptime assert B == Indexed[V]
        ref consumer = rebind[downcast[A, _Consumer]](action)
        return rebind_var[A.Out](consumer.apply(rebind_var[Indexed[V]](binding^)._into_view()))


struct _Inputs[*Xs: TensorLike]:
    comptime Result[N: _Node] = _ScalarDType[N.Bound[*Self.Xs.Map[_Template]()].Element]

    @staticmethod
    def apply[i: Int, I: _Invocation, N: _Node, A: _Result](
        var operation: I, node: N, action: A, *args: *Self.Xs,
    ) raises -> I.Out[A]:
        comptime if i == Self.Xs.length:
            return operation.invoke(node, action)
        else:
            ref x = args[i]
            _layout[False](x)
            var item = Indexed(_tile(x))
            return Self.apply[i+1](_Slot(operation^, Pointer(to=item)), node, action, *args)


trait _Action(_Result):
    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Out: ...


trait _Writer(_Action):
    # Return the initialized prefix length. Only compact exposes it.
    def write[gpu: Bool, V: _IndexedView & Copyable, O: TensorLike](
        self, ctx: _Context, view: V, mut out: O,
    ) raises -> Int: ...


def _run[
    dense: Bool,
    R: Movable & Deinitable,
    K: def[gpu: Bool, V: _IndexedView & Copyable](_Context, V) raises -> R,
    N: _Node, *Xs: TensorLike,
](node: N, use: K, *inputs: *Xs) raises -> R:
    return _bind_inputs[dense, False](node, use, 0, *inputs)


def _bind_inputs[
    dense: Bool, broadcast: Bool,
    R: Movable & Deinitable,
    K: def[gpu: Bool, V: _IndexedView & Copyable](_Context, V) raises -> R,
    N: _Node, *Xs: TensorLike,
](node: N, use: K, axis: Int, *inputs: *Xs) raises -> R:
    comptime for i in range(Xs.length):
        comptime if Xs[i].rank != 1:
            comptime assert dense, "expected a vector"
            comptime assert N._pointwise, "multidimensional jobs must preserve positions"
    var host = _on_host(*inputs)
    var ctx = inputs[0].context()

    def consume[V: _IndexedView & Copyable](var view: V) raises {imm} -> R:
        def launch[gpu: Bool]() raises {imm} -> R:
            return use[gpu, V](ctx, view)

        return _execute(host, launch)

    comptime if broadcast:
        comptime assert Xs.length == 2
        var positions = _coordinates(axis, inputs[0], inputs[1])
        var right = Indexed(_Reindexed(_tile(inputs[1]), positions^))
        var invoke = _Invoke()
        return invoke.invoke(node, _Use(consume), Indexed(_tile(inputs[0])), right)
    else:
        return _Inputs[*Xs].apply[0](_Invoke(), node, _Use(consume), *inputs)
