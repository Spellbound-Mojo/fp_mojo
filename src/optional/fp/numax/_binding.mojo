"""Borrow tensor slots through the ordinary indexed expression."""

from fp.arrays import Indexed
from fp.arrays._execution import _Invocation, _Slot
from fp.arrays._terminals import _Result
from fp.arrays._expression import ArrayBinding, Expression
from ._results import _Buffer, _Decode, _Storage, _Field, _Tagged
from fp.arrays.indexed import _Pairs
from fp.iteration._views import _ZipView, _Pointwise, _Reindexed, _Stride
from fp.arrays._plan import _source, _Input, _Node, _At, _at_positions
from fp.callables._static import _ScalarFields
from fp.iteration._properties import _ScalarDType, _NativeScalar
from fp.iteration._sources import _IndexedView
from ._matrix import _Dims, _shape_of, _RowShape, _sequences, _Coordinates, _dimensions
from layout import ImmTileTensor, TensorLayout, TileTensor, row_major
from numax.core import TensorLike, is_row_major
from numax.core.tensor import reshape_dyn
from std.builtin.rebind import downcast, rebind_var
from ._placement import _Context, _execute, _on_host, _layout, _contiguous, _domain


trait _AxisSource(_IndexedView):
    comptime rank: Int

    def _extent[i: Int](self) -> Int: ...

    def _positions[R: _AxisSource](self, axis: Int, right: R) raises -> _Coordinates[Self.rank]: ...


@fieldwise_init
struct _Tile[d: DType, L: TensorLayout, o: ImmOrigin](_AxisSource, _ScalarFields):
    comptime rank = Self.L.rank
    comptime Element = Scalar[Self.d]
    var data: ImmTileTensor[Self.d, Self.L, Self.o]
    var size: Int64

    def __len__(self) -> Int:
        return Int(self.size)

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        comptime if Self.L.rank == 1:
            return self.data[index]
        else:
            # Only checked row-major coordinates can be read linearly.
            return self.data.unsafe_ptr()[unsafe_offset=index]

    def _extent[i: Int](self) -> Int:
        return Int(self.data.dim[i]())

    def _positions[R: _AxisSource](self, axis: Int, right: R) raises -> _Coordinates[Self.rank]:
        var shape = _sequences(axis, self.data)
        # Repeating an extent is a zero logical stride. A flat vector
        # still follows retained row-major order, including empty axes.
        var extents = List[Int](capacity=Self.rank)
        comptime if R.rank == 1:
            if len(right) != shape.rows and len(right) != 1:
                raise Error("broadcast vector must match the retained axes")
            comptime for i in range(Self.rank):
                extents.append(1 if i == axis or len(right) == 1 else self._extent[i]())
        else:
            comptime assert R.rank == Self.rank - 1 or R.rank == Self.rank, "broadcast shape must match the retained axes"
            comptime for i in range(R.rank):
                comptime if R.rank < Self.rank:
                    if i == axis:
                        extents.append(1)
                extents.append(right._extent[i]())
            if len(extents) < Self.rank:
                extents.append(1)

        var axes = List[Tuple[Int64, Int64]](length=Self.rank, fill=(Int64(0), Int64(0)))
        var stride = Int64(1)
        comptime for i in range(Self.rank - 1, -1, -1):
            var n = self._extent[i]()
            var m = extents[i]
            if m != 1 and (i == axis or m != n):
                raise Error("broadcast shape must match the retained axes")
            axes[i] = (Int64(n), Int64(0) if m == 1 else stride)
            if len(right):
                stride *= Int64(m)
        return _Coordinates[Self.rank](axes, 0, self.size)


def _tile[o: ImmOrigin, X: TensorLike](ref[o] x: X) -> _Tile[X.dtype, X.LayoutType, o]:
    return _Tile(x.tile(), Int64(x.size()))


@fieldwise_init
struct _Along[R: _Node](_Node):
    # Bind maps on the vector before repeating coordinates. Only the
    # resulting independent view reaches the consumer.
    comptime Root = Self
    comptime _pointwise = True
    comptime _across[i: Int] = Self.R._slot == i
    comptime Bound[*Bs: ArrayBinding & Copyable] = _At[Self.R.Bound[*Bs], _Coordinates[downcast[Bs[0]._Source, _AxisSource].rank]]
    var operand: Self.R
    var axis: Int

    def _bind[*Bs: ArrayBinding & Copyable](
        self, args: VariadicPack[False, *Bs],
    ) raises -> Expression[Self.Bound[*Bs]]:
        comptime V = downcast[Bs[0]._Source, _AxisSource]
        comptime Right = downcast[Bs[1]._Source, _AxisSource]
        comptime assert V.rank >= 2, "axis broadcast requires a matrix or higher-rank tensor"
        var matrix = rebind_var[Indexed[V]](args[0].copy())._into_view()
        var source = rebind_var[Indexed[Right]](args[1].copy())._into_view()
        var positions = matrix._positions(self.axis, source)
        var right = self.operand._bind[*Bs](args)
        return _at_positions(right^, positions^)


# Only result type inference uses a static origin. The reader itself is
# always constructed at the actual borrow of each argument below.
comptime _Template[X: TensorLike]: ArrayBinding & Copyable = Indexed[
    _Tile[X.dtype, X.LayoutType, ImmStaticOrigin]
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
    comptime Element[N: _Node] = N.Bound[*Self.Xs.Map[_Template]()].Element
    comptime Result[N: _Node] = _ScalarDType[Self.Element[N]]

    @staticmethod
    def apply[i: Int, I: _Invocation, N: _Node, A: _Result, gather: Bool = False, metadata: Bool = False](
        var operation: I, node: N, action: A, *args: *Self.Xs,
    ) raises -> I.Out[A]:
        comptime if i == Self.Xs.length:
            return operation.invoke(node, action)
        else:
            ref x = args[i]
            comptime if gather and Self.Xs[i].rank > 1 and not is_row_major[Self.Xs[i]]:
                if not _contiguous(x) and not metadata:
                    # NuMax owns the physical read. Restore logical axes on
                    # the compact storage and retain it through completion.
                    var held = reshape_dyn[rank=1](x, x.size())
                    var tile = TileTensor(held.tile().unsafe_ptr(), row_major(_dimensions(x)))
                    var packed = Indexed(_Tile(tile.as_imm(), Int64(x.size())))
                    return Self.apply[i+1, gather=True](_Slot(operation^, Pointer(to=packed)), node, action, *args)
            else:
                _layout[False](x)
            var item = Indexed(_tile(x))
            return Self.apply[i+1, gather=gather, metadata=metadata](_Slot(operation^, Pointer(to=item)), node, action, *args)


# Bind a selected view directly into slot zero. Keep its true origins
# through the final use, just like the ordinary input tile borrows.
def _resume[
    R: Movable & Deinitable, K: def[A: _IndexedView & Copyable](var A) raises -> R,
    N: _Node, V: _IndexedView & Copyable, *Xs: TensorLike,
](node: N, var selected: V, var use: K, *inputs: *Xs) raises -> R:
    var first = Indexed(selected^)
    return _Inputs[*Xs].apply[1](_Slot(_Invoke(), Pointer(to=first)), node, _Use(use^), *inputs)


trait _Action(_Result):
    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Out: ...


trait _Resident(_Action):
    comptime Stored: Movable & Deinitable

    def resident[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Stored: ...


trait _Writer(_Action):
    comptime Value: Movable & Deinitable
    comptime exact: Bool = False

    # Return the initialized prefix length. Only compact exposes it.
    def write[gpu: Bool, V: _IndexedView & Copyable, D: _Buffer](
        self, ctx: _Context, view: V, capacity: Int, dst: D,
    ) raises -> Int: ...


def _run[
    dense: Bool,
    R: Movable & Deinitable,
    K: def[gpu: Bool, V: _IndexedView & Copyable](_Context, V) raises -> R,
    N: _Node, *Xs: TensorLike, gather: Bool = False,
](node: N, use: K, *inputs: *Xs) raises -> R:
    comptime for i in range(Xs.length):
        comptime if N._changed and not N._across[i]:
            comptime assert Xs[i].rank == Xs[0].rank, "expected equal tensor ranks"
        comptime if N._across[i]:
            comptime assert not N._positional[i], "an axis vector cannot also supply matrix positions"
        comptime if Xs[i].rank != 1:
            comptime assert dense, "expected a vector"
            comptime assert N._pointwise, "multidimensional jobs must preserve positions"
    var host = _on_host(*inputs)
    var ctx = inputs[0].context()

    def consume[V: _IndexedView & Copyable](var view: V) raises {imm} -> R:
        def launch[gpu: Bool]() raises {imm} -> R:
            return use[gpu, V](ctx, view)

        return _execute(host, launch)

    return _Inputs[*Xs].apply[0, gather=gather](_Invoke(), node, _Use(consume), *inputs)


# Match lengths before binding the ordinary zip. Truncation is correct
# between independent operands but would corrupt a single logical value.
@fieldwise_init
struct _FromColumns[T: Movable & Deinitable, slot: Int](_Node):
    comptime Root = Self
    comptime _pointwise = True
    comptime count = 3 if _Decode[Self.T].result else 2
    comptime _positional[i: Int] = Self.slot <= i < Self.slot + Self.count
    comptime Source[i: Int, *Bs: ArrayBinding & Copyable] = downcast[Bs[Self.slot + i]._Source, _IndexedView]
    comptime Right[*Bs: ArrayBinding & Copyable] = (
        _Pairs[Self.Source[1, *Bs], Self.Source[2, *Bs]] if _Decode[Self.T].result else Self.Source[1, *Bs]
    )
    comptime View[A: _IndexedView, B: _IndexedView] = _ZipView[
        A, B, Self.T, _Decode[Self.T].read[A.Element, B.Element]
    ]
    comptime Bound[*Bs: ArrayBinding & Copyable] = Indexed[Self.View[Self.Source[0, *Bs], Self.Right[*Bs]]]

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        comptime assert Bs.length >= Self.slot + Self.count, "missing tensor columns"
        comptime for i in range(1, Self.count):
            if len(args[Self.slot]) != len(args[Self.slot + i]):
                raise Error("columns require equal lengths")
        var a = _source(_Input[Self.slot]()._bind[*Bs](args))
        var b = _source(_Input[Self.slot + 1]()._bind[*Bs](args))
        var right: Self.Right[*Bs]
        comptime if _Decode[Self.T].result:
            var c = _source(_Input[Self.slot + 2]()._bind[*Bs](args))
            right = rebind_var[Self.Right[*Bs]](_Pairs[type_of(b), type_of(c)](b^, c^))
        else:
            right = rebind_var[Self.Right[*Bs]](b^)
        return Expression(Indexed(Self.View[type_of(a), type_of(right)](a^, right^)))


# Feed completed vector columns back through the normal slot binder.
# Include the boundary or key tensor in placement and layout checks.
def _stored[
    T: Movable & Deinitable, X: TensorLike, R: Movable & Deinitable,
    K: def[gpu: Bool, V: _IndexedView & Copyable](_Context, V) raises -> R,
](values: _Storage[T].Out, owner: X, use: K) raises -> R:
    from numax.core.tensor import Dynamic
    comptime if _NativeScalar[T]:
        return _run[False](_Input[0](), use, rebind[Dynamic[_ScalarDType[T], 1]](values), owner)
    elif _Decode[T].result:
        comptime A = Dynamic[_ScalarDType[_Tagged[T].X], 1]
        comptime B = Dynamic[_ScalarDType[_Tagged[T].Y], 1]
        ref x = rebind[Tuple[Dynamic[.int32, 1], A, B]](values)
        return _run[False](_FromColumns[T, 0](), use, x[0], x[1], x[2], owner)
    else:
        comptime F = _Decode[T].Fields
        comptime A = Dynamic[_ScalarDType[_Field[F, 0]], 1]
        comptime B = Dynamic[_ScalarDType[_Field[F, 1]], 1]
        ref x = rebind[Tuple[A, B]](values)
        return _run[False](_FromColumns[T, 0](), use, x[0], x[1], owner)


# Recover logical extents through the ordinary view constructors. This
# reads metadata only. A zip must check *both* shapes before any read,
# even if their size is zero or their physical inputs have equal shapes.
trait _Rectangular:
    def _dims[rank: Int](self) raises -> _Dims[rank]: ...


def _extents[rank: Int, V: _IndexedView](view: V) raises -> _Dims[rank]:
    comptime if rank == 1:
        var dims = _Dims[1]()
        dims[0] = rebind_var[_Dims[1].Ts[0]](Int64(len(view)))
        return rebind_var[_Dims[rank]](dims)
    else:
        return rebind[downcast[V, _Rectangular]](view)._dims[rank]()


__extension _Tile(_Rectangular):
    def _dims[rank: Int](self) raises -> _Dims[rank]:
        comptime assert rank == Self.rank, "expected equal tensor ranks"
        var dims = _Dims[rank]()
        comptime for i in range(rank):
            dims[i] = rebind_var[_Dims[rank].Ts[i]](Int64(self._extent[i]()))
        return dims


__extension _Pointwise(_Rectangular):
    def _dims[rank: Int](self) raises -> _Dims[rank]:
        return _extents[rank](self.source)


__extension _ZipView(_Rectangular):
    def _dims[rank: Int](self) raises -> _Dims[rank]:
        var dims = _extents[rank](self.right)
        # Numbering pairs a virtual vector of positions with the item.
        comptime if Self.L != _Stride:
            var left = _extents[rank](self.left)
            comptime for i in range(rank):
                if left[i].value() != dims[i].value():
                    raise Error("expected equal tensor shapes")
        return dims


__extension _Reindexed(_Rectangular):
    def _dims[rank: Int](self) raises -> _Dims[rank]:
        return rebind[_Coordinates[rank]](self.positions).dims


def _visit[
    rank: Int, N: _Node, R: Movable & Deinitable,
    K: def[gpu: Bool, V: _IndexedView & Copyable](_Context, V, _Dims[rank]) raises -> R,
    *Xs: TensorLike,
](node: N, use: K, *inputs: *Xs) raises -> R:
    comptime if not N._changed:
        _domain[N._across[1], gather=True](inputs[0], *inputs)
    var dims = _dimensions(inputs[0])

    def consume[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises {imm} -> R:
        comptime if N._changed:
            return use[gpu, V](ctx, view, _extents[rank](view))
        else:
            return use[gpu, V](ctx, view, rebind_var[_Dims[rank]](dims))

    return _run[True, gather=True](node, consume, *inputs)

# Seed counts and population checks need the shape before the first
# transition or predicate. Bind descriptors only. No values are read.
def _axis_shape[N: _Node, *Xs: TensorLike](node: N, axis: Int, *inputs: *Xs) raises -> _RowShape:
    comptime assert not N._flat, "finish axis operations before flattening"
    comptime rank = Xs[0].rank

    comptime if not N._changed:
        _domain[N._across[1], gather=True](inputs[0], *inputs)
        return _shape_of[rank](axis, _dimensions(inputs[0]))
    else:
        # Only this descriptor query may see a padded tile without its
        # gather. The execution binder still validates and packs it.
        def inspect[V: _IndexedView & Copyable](var view: V) raises {imm axis} -> _RowShape:
            return _shape_of[rank](axis, _extents[rank](view))

        return _Inputs[*Xs].apply[0, gather=True, metadata=True](_Invoke(), node, _Use(inspect), *inputs)
