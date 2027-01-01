"""Borrow contiguous tensor slots through the ordinary indexed expression."""

from fp.arrays import Indexed
from fp.arrays._execution import _Invocation, _Slot
from fp.arrays._terminals import _Result
from fp.arrays._expression import ArrayBinding
from fp.arrays._plan import _Node
from fp.callables._static import _ScalarFields
from fp.iteration._properties import _ScalarDType
from fp.iteration._sources import _IndexedView
from layout import ImmTileTensor, TensorLayout
from numax.core import TensorLike
from std.builtin.rebind import downcast, rebind_var
from ._placement import _vector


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


# Only result type inference uses a static origin. The reader itself is
# always constructed at the actual borrow of each argument below.
comptime _Template[X: TensorLike]: ArrayBinding & Copyable = Indexed[
    _Tile[X.dtype, X.LayoutType, ImmStaticOrigin]
]
comptime _DType[N: _Node, *Xs: TensorLike] = _ScalarDType[N.Bound[*Xs.Map[_Template]()].Element]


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
    @staticmethod
    def apply[i: Int, I: _Invocation, N: _Node, A: _Result](
        var operation: I, node: N, action: A, *args: *Self.Xs,
    ) raises -> I.Out[A]:
        comptime if i == Self.Xs.length:
            return operation.invoke(node, action)
        else:
            ref x = args[i]
            _vector(x)
            var item = Indexed(_Tile(x.tile(), Int64(x.size())))
            return Self.apply[i+1](_Slot(operation^, Pointer(to=item)), node, action, *args)


def _bind[
    R: Movable & Deinitable, K: def[V: _IndexedView & Copyable](var V) raises -> R,
    N: _Node, *Xs: TensorLike,
](node: N, var use: K, *inputs: *Xs) raises -> R:
    return _Inputs[*Xs].apply[0](_Invoke(), node, _Use(use^), *inputs)
