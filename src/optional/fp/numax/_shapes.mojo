"""Compose coordinate changes on the host and bind a single indexed read."""

from fp.algebra._parallel import ParallelMonoid
from fp.arrays._plan import _Node, _Input, _Map, _WithIndex
from fp.arrays._stages import _StaticMaps, stage as _stage
from fp.arrays.indexed import Indexed
from fp.arrays._terminals import _FoldRows
from fp.callables.protocols import Unary
from fp.iteration._sources import _check_slice, _IndexedView
from fp.iteration._views import _Reindexed
from fp.iteration._properties import _ScalarDType
from fp.iteration.consumers import Fold
from numax.core import TensorLike
from numax.core.tensor import Dynamic
from std.builtin.rebind import rebind_var, downcast
from fp.arrays._expression import ArrayBinding
from layout import row_major
from ._binding import _Template, _Invoke, _Use, _run
from ._placement import _Context, _domain
from ._selection import _check_size
from ._matrix import _Answer, _Coordinates, _Dims, _dimensions, _RowLayout, _shape_of, _check_statistic, _statistic
from ._results import _Storage, _FoldStorage
from ._ordered import _FoldEach, _Ordered
from ._read import _materialize


# Changes live only on the host. Compose them before a device borrow.
# One output axis is an extent and a signed stride in the source view.
@fieldwise_init
struct _Change(Copyable):
    var axis: Int
    var order: Optional[List[Int]]
    var window: Optional[Tuple[Int, Int]]

    def apply(self, mut axes: List[Tuple[Int64, Int64]], mut base: Int64, mut size: Int64) raises:
        if self.order:
            if len(self.order.value()) != len(axes):
                raise Error("expected one entry per tensor axis")
            var seen = List[Bool](length=len(axes), fill=False)
            var reordered = List[Tuple[Int64, Int64]](capacity=len(axes))
            for i in self.order.value():
                if i < 0 or i >= len(axes) or seen[i]:
                    raise Error("expected a permutation of tensor axes")
                seen[i] = True
                reordered.append(axes[i])
            axes = reordered^
            return
        if self.axis < 0 or self.axis >= len(axes):
            raise Error("axis outside tensor rank")
        var (n, stride) = axes[self.axis]
        if self.window:
            var (start, stop) = self.window.value()
            _check_slice(Int(n), start, stop, 1)
            if size:
                size = (size // n) * Int64(stop - start)
                if size:
                    base += Int64(start) * stride
            axes[self.axis] = (Int64(stop - start), stride)
        elif size and n > 1:
            base += (n - 1) * stride
            axes[self.axis] = (n, -stride)


def _transform[rank: Int](dims: _Dims[rank], n: Int, changes: List[_Change]) raises -> _Coordinates[rank]:
    var axes = List[Tuple[Int64, Int64]](capacity=rank)
    var logical = row_major(dims)
    comptime for i in range(rank):
        axes.append((Int64(dims[i].value()), Int64(logical.stride[i]().value())))
    var base = Int64(0)
    var size = Int64(n)
    for change in changes:
        change.apply(axes, base, size)
    return _Coordinates[rank](axes, base, size)


# A matrix consumer needs only the final dimensions and a read of
# each logical position. Keep its input owners in the binding scope.
trait _Shaped(Movable, Deinitable):
    comptime Binding[*Xs: TensorLike]: ArrayBinding
    comptime _Item[*Xs: TensorLike] = Self.Binding[*Xs].Element

    def _visit[
        rank: Int, R: Movable & Deinitable,
        K: def[gpu: Bool, V: _IndexedView & Copyable](_Context, V, _Dims[rank]) raises -> R,
        *Xs: TensorLike,
    ](self, use: K, *inputs: *Xs) raises -> R: ...


@fieldwise_init
struct _Original[N: _Node](_Shaped):
    var node: Self.N
    comptime Binding[*Xs: TensorLike] = Self.N.Bound[*Xs.Map[_Template]()]

    def _visit[
        rank: Int, R: Movable & Deinitable,
        K: def[gpu: Bool, V: _IndexedView & Copyable](_Context, V, _Dims[rank]) raises -> R,
        *Xs: TensorLike,
    ](self, use: K, *inputs: *Xs) raises -> R:
        _domain[Self.N._across[1], gather=True](inputs[0], *inputs)
        var dims = _dimensions(inputs[0])

        def consume[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises {imm} -> R:
            return use[gpu, V](ctx, view, rebind_var[_Dims[rank]](dims))

        return _run[True, gather=True](self.node, consume, *inputs)


@fieldwise_init
struct _AlongFold[J: _Shaped, C: Fold, make: def() thin -> C, parallel: AnyType]:
    var job: Self.J
    var axis: Int

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> _FoldStorage[Self.C].Out:
        """Return one completed vector per scalar result of the row consumer."""
        comptime rank = Xs[0].rank
        comptime Out = _FoldStorage[Self.C].Out

        def fold[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V, dims: _Dims[rank]) raises {imm} -> Out:
            var action = _FoldEach[Self.C, Self.make, Self.parallel](_shape_of[rank](self.axis, dims))
            return action.run[gpu](ctx, view)

        return self.job._visit[rank](fold, *inputs)


@fieldwise_init
struct _AlongOrder[J: _Shaped, P: ParallelMonoid, reverse: Bool, exclusive: Bool, prefixes: Bool]:
    var job: Self.J
    var axis: Int
    comptime Action[*Xs: TensorLike] = _Ordered[
        Self.J._Item[*Xs], Self.P, Self.prefixes, Self.reverse, Self.exclusive, Xs[0].rank
    ]

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Self.Action[*Xs].Out:
        """Return totals along the requested axis and any requested prefixes."""
        comptime rank = Xs[0].rank
        comptime Out = Self.Action[*Xs].Out

        def reduce[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V, dims: _Dims[rank]) raises {imm} -> Out:
            var action = Self.Action[*Xs](_shape_of[rank](self.axis, dims), True, dims)
            return action.run[gpu](ctx, view)

        return self.job._visit[rank](reduce, *inputs)


@fieldwise_init
struct _AlongStatistic[J: _Shaped, op: StaticString, paired: Bool = False]:
    var job: Self.J
    var axis: Int
    var ddof: Int

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> _Answer[Self.paired, True, _ScalarDType[Self.J._Item[*Xs]]]:
        """Reduce the projected tensor on the input context with `view.sum(axis=0).run(x)`."""
        comptime rank = Xs[0].rank
        comptime d = _ScalarDType[Self.J._Item[*Xs]]
        comptime Out = _Answer[Self.paired, True, d]
        comptime reduction = "sum" if Self.op == "count" else Self.op

        def reduce[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V, dims: _Dims[rank]) raises {imm} -> Out:
            var shape = _shape_of[rank](self.axis, dims)
            comptime if Self.op == "count":
                _check_size(shape.columns)
            _check_statistic[reduction, gpu, Self.paired](shape, self.ddof)
            # NuMax owns the reduction and requires a physical operand.
            var values = rebind_var[Dynamic[d, rank]](_materialize[gpu, _Storage[V.Element]](ctx, view, row_major(dims)))
            return _statistic[reduction, True, gpu, Self.paired](values, self.axis, shape, self.ddof)

        return self.job._visit[rank](reduce, *inputs)


@fieldwise_init
struct _Reshape[
    J: _Shaped, flat: Bool = False, multi: Bool = False, matrix_only: Bool = False,
    P: _Node = _Input[0], numbered: Bool = False,
](_StaticMaps, _Shaped):
    var source: Self.J
    var changes: List[_Change]
    var post: Self.P
    comptime Next[flat: Bool, multi: Bool, matrix: Bool] = _Reshape[
        Self.J, flat, multi, matrix, Self.P, Self.numbered
    ]
    comptime _Mapped[F: Unary & Copyable] = _Reshape[
        Self.J, Self.flat, Self.multi, Self.matrix_only, _Map[Self.P, F], Self.numbered
    ]

    def _static_map[F: Unary & Copyable](deinit self, var op: F) -> Self._Mapped[F]:
        return self^.map(op^)

    def map[F: Unary & Copyable](deinit self, var stage: F) -> Self._Mapped[F]:
        """Apply a stage in output order, as in `indexed().transpose().map(stage)`."""
        return Self._Mapped[F](self.source^, self.changes^, _Map(self.post^, stage^))

    def map_with_index[
        A: Movable & Deinitable, Y: Movable & Deinitable, //, f: def(var Int, var A) thin -> Y,
    ](deinit self) -> _Reshape[Self.J, Self.flat, Self.multi, Self.matrix_only, _WithIndex[Self.P, type_of(_stage[f]())], True]:
        """Number the current logical positions with `view.map_with_index[label]()`."""
        return _Reshape[Self.J, Self.flat, Self.multi, Self.matrix_only, _WithIndex[Self.P, type_of(_stage[f]())], True](
            self.source^, self.changes^, _WithIndex(self.post^, _stage[f]())
        )

    def flatten(deinit self) -> Self.Next[True, Self.multi, Self.matrix_only]:
        """Read the final shape in row-major order with `view.flatten()`."""
        return Self.Next[True, Self.multi, Self.matrix_only](self.source^, self.changes^, self.post^)

    # A numbered map observes the shape at its own point in the chain.
    # Freeze that view before changing axes again, with no tensor write.
    # Plain independent maps can move across later coordinate changes.
    comptime Changed[requires_axes: Bool, matrix: Bool] = (
        _Reshape[Self, multi=requires_axes, matrix_only=matrix] if Self.numbered else
        Self.Next[False, requires_axes, matrix]
    )

    def _change[requires_axes: Bool, matrix: Bool](deinit self, var edit: _Change) -> Self.Changed[requires_axes, matrix]:
        comptime Out = Self.Changed[requires_axes, matrix]
        comptime if Self.numbered:
            var changes = List[_Change]()
            changes.append(edit^)
            return rebind_var[Out](_Reshape[Self, multi=requires_axes, matrix_only=matrix](self^, changes^, _Input[0]()))
        else:
            self.changes.append(edit^)
            return rebind_var[Out](Self.Next[False, requires_axes, matrix](self.source^, self.changes^, self.post^))

    def transpose(deinit self) -> Self.Changed[True, True] where not Self.flat:
        """Exchange the two matrix axes with `view.transpose()`."""
        return self^._change[True, True](_Change(0, Optional[List[Int]]([1, 0]), None))

    def permute(deinit self, *axes: Int) -> Self.Changed[True, Self.matrix_only] where not Self.flat:
        """Reorder the current axes with `view.permute(2, 0, 1)`."""
        var order = List[Int](capacity=len(axes))
        for axis in axes:
            order.append(axis)
        return self^._change[True, Self.matrix_only](_Change(0, Optional(order^), None))

    def reverse(deinit self, axis: Int) -> Self.Changed[Self.multi, Self.matrix_only] where not Self.flat:
        """Reverse a current axis with `view.reverse(axis=0)`."""
        return self^._change[Self.multi, Self.matrix_only](_Change(axis, None, None))

    def slice(deinit self, start: Int, stop: Int, *, axis: Int) -> Self.Changed[True, Self.matrix_only] where not Self.flat:
        """Restrict the current shape with `view.slice(1, 3, axis=0)`."""
        return self^._change[True, Self.matrix_only](_Change(axis, None, Optional((start, stop))))

    comptime Binding[*Xs: TensorLike] = Self.P.Bound[downcast[Self.J.Binding[*Xs], ArrayBinding & Copyable]]
    comptime Rank[X: TensorLike] = 1 if Self.flat else X.rank
    comptime Out[*Xs: TensorLike] = _Storage[Self._Item[*Xs]].Output[_RowLayout[Self.Rank[Xs[0]]]]

    def _visit[
        rank: Int, R: Movable & Deinitable,
        K: def[gpu: Bool, V: _IndexedView & Copyable](_Context, V, _Dims[rank]) raises -> R,
        *Xs: TensorLike,
    ](self, use: K, *inputs: *Xs) raises -> R:
        comptime n = Xs[0].rank
        comptime assert not Self.matrix_only or n == 2, "transpose requires a matrix"
        comptime assert not Self.multi or n > 1, "permute and axis slice require a matrix or higher-rank tensor"

        def change[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V, source: _Dims[n]) raises {imm} -> R:
            var dims = source
            comptime if n == 1:
                dims[0] = rebind_var[_Dims[n].Ts[0]](Int64(len(view)))
            var order = _transform[n](dims, len(view), self.changes)
            var result: _Dims[rank]
            comptime if Self.flat:
                result = _Dims[rank]()
                result[0] = rebind_var[_Dims[rank].Ts[0]](Int64(len(order)))
            else:
                result = rebind_var[_Dims[rank]](order.dims)

            def finish[A: _IndexedView & Copyable](var items: A) raises {imm} -> R:
                return use[gpu, A](ctx, items, result)

            var transformed = Indexed(_Reindexed(view.copy(), order^))
            var operation = _Invoke()
            return operation.invoke(self.post, _Use(finish), transformed)

        return self.source._visit[n](change, *inputs)

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Self.Out[*Xs]:
        """Complete the transformed view with `view.run(x)` on the input context."""
        comptime rank = Self.Rank[Xs[0]]
        comptime Out = Self.Out[*Xs]

        def render[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V, dims: _Dims[rank]) raises -> Out:
            return rebind_var[Out](_materialize[gpu, _Storage[V.Element]](ctx, view, row_major(dims)))

        return self._visit[rank](render, *inputs)

    def sum(deinit self, axis: Int) -> _AlongStatistic[Self, "sum"] where not Self.flat:
        """Reduce the final tensor with `view.sum(axis=0).run(x)`. NuMax needs one dense projection."""
        return _AlongStatistic[Self, "sum"](self^, axis, 0)

    def fold_rows[C: Fold, //, make: def() thin -> C, parallel: AnyType = NoneType](
        deinit self, *, axis: Int = 1,
    ) -> _AlongFold[Self, C, make, parallel] where not Self.flat:
        """Read transformed rows directly with `view.fold_rows[total]().run(x)`."""
        _FoldRows[C, make, parallel]._check()
        return _AlongFold[Self, C, make, parallel](self^, axis)

    def combine_all[M: ParallelMonoid](deinit self, axis: Int) -> _AlongOrder[
        Self, M, False, False, False
    ] where not Self.flat:
        """Combine transformed slices in order with `view.combine_all[Add](axis=0)`."""
        return _AlongOrder[Self, M, False, False, False](self^, axis)

    def prefix[M: ParallelMonoid, reverse: Bool = False, exclusive: Bool = False](
        deinit self, *, axis: Int = 1,
    ) -> _AlongOrder[Self, M, reverse, exclusive, True] where not Self.flat:
        """Use `view.prefix[Add]()` to keep emissions at the transformed coordinates."""
        return _AlongOrder[Self, M, reverse, exclusive, True](self^, axis)


comptime _Shape[N: _Node, flat: Bool = False, multi: Bool = False, matrix_only: Bool = False] = _Reshape[
    _Original[N], flat, multi, matrix_only
]


def _shape_plan[N: _Node](var node: N) -> _Shape[N]:
    return _Shape[N](_Original(node^), List[_Change](), _Input[0]())
