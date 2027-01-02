"""Compose coordinate changes on the host and bind a single indexed read."""

from fp.algebra._parallel import ParallelMonoid
from fp.arrays._plan import _Node, _source, _At
from fp.arrays._jobs import Plan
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
from fp.arrays._expression import ArrayBinding, Expression
from layout import row_major
from ._binding import _AxisSource, _Inputs, _visit, _extents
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


# Adjacent edits share a single position map. A map or zip between
# edits binds its own view first, so numbering observes that exact order.
trait _Edited:
    comptime Base: _Node
    comptime needs_axes: Bool
    comptime needs_matrix: Bool
    def _parts(deinit self) -> Tuple[Self.Base, List[_Change]]: ...


@fieldwise_init
struct _Axes[N: _Node, multi: Bool, matrix: Bool, flat: Bool](_Node, _Edited):
    comptime Base = Self.N
    comptime needs_axes = Self.multi
    comptime needs_matrix = Self.matrix
    comptime Root = Self
    comptime _pointwise = Self.N._pointwise
    comptime _changed = True
    comptime _flat = Self.flat
    comptime _positional[i: Int] = Self.N._positional[i]
    comptime _across[i: Int] = Self.N._across[i]
    comptime Rank[*Bs: ArrayBinding & Copyable] = downcast[Bs[0]._Source, _AxisSource].rank
    comptime Bound[*Bs: ArrayBinding & Copyable] = _At[Self.N.Bound[*Bs], _Coordinates[Self.Rank[*Bs]]]
    var parent: Self.N
    var changes: List[_Change]

    def _parts(deinit self) -> Tuple[Self.Base, List[_Change]]:
        return (self.parent^, self.changes^)

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        comptime rank = Self.Rank[*Bs]
        comptime assert not Self.matrix or rank == 2, "transpose requires a matrix"
        comptime assert not Self.multi or rank > 1, "permute and axis slice require a matrix or higher-rank tensor"
        var source = _source(self.parent._bind[*Bs](args))
        var dims = _extents[rank](source)
        var order = _transform[rank](dims, len(source), self.changes)
        return Expression(Indexed(_Reindexed(source^, order^)))


comptime _Shape[N: _Node, flat: Bool = False, multi: Bool = False, matrix_only: Bool = False] = Plan[_Axes[
    downcast[N, _Edited].Base if conforms_to(N, _Edited) else N,
    multi or (conforms_to(N, _Edited) and downcast[N, _Edited].needs_axes),
    matrix_only or (conforms_to(N, _Edited) and downcast[N, _Edited].needs_matrix), flat
]]


def _edit[flat: Bool, multi: Bool, matrix: Bool, N: _Node](
    var node: N, var edit: Optional[_Change],
) -> _Shape[N, flat, multi, matrix]:
    comptime assert not N._flat, "finish axis changes before flattening"
    comptime T = _Shape[N, flat, multi, matrix].N
    var base: T.N
    var changes: List[_Change]
    comptime if conforms_to(N, _Edited):
        var (origin, pending) = rebind_var[downcast[N, _Edited]](node^)._parts()
        base = rebind_var[T.N](origin^)
        changes = pending^
    else:
        base = rebind_var[T.N](node^)
        changes = List[_Change]()
    if edit:
        changes.append(edit.take())
    return Plan(T(base^, changes^))


@fieldwise_init
struct _AlongFold[J: _Node, C: Fold, make: def() thin -> C, parallel: AnyType]:
    var job: Self.J
    var axis: Int

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> _FoldStorage[Self.C].Out:
        """Return one completed vector per scalar result of the row consumer."""
        comptime assert not Self.J._flat, "finish axis operations before flattening"
        comptime rank = Xs[0].rank
        comptime Out = _FoldStorage[Self.C].Out

        def fold[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V, dims: _Dims[rank]) raises {imm} -> Out:
            var action = _FoldEach[Self.C, Self.make, Self.parallel](_shape_of[rank](self.axis, dims))
            return action.run[gpu](ctx, view)

        return _visit[rank](self.job, fold, *inputs)


@fieldwise_init
struct _AlongOrder[J: _Node, P: ParallelMonoid, reverse: Bool, exclusive: Bool, prefixes: Bool]:
    var job: Self.J
    var axis: Int
    comptime Action[*Xs: TensorLike] = _Ordered[
        _Inputs[*Xs].Element[Self.J], Self.P, Self.prefixes, Self.reverse, Self.exclusive, Xs[0].rank
    ]

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Self.Action[*Xs].Out:
        """Return totals along the requested axis and any requested prefixes."""
        comptime assert not Self.J._flat, "finish axis operations before flattening"
        comptime rank = Xs[0].rank
        comptime Out = Self.Action[*Xs].Out

        def reduce[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V, dims: _Dims[rank]) raises {imm} -> Out:
            var action = Self.Action[*Xs](_shape_of[rank](self.axis, dims), True, dims)
            return action.run[gpu](ctx, view)

        return _visit[rank](self.job, reduce, *inputs)


@fieldwise_init
struct _AlongStatistic[J: _Node, op: StaticString, paired: Bool = False]:
    var job: Self.J
    var axis: Int
    var ddof: Int

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> _Answer[Self.paired, True, _ScalarDType[_Inputs[*Xs].Element[Self.J]]]:
        """Reduce the projected tensor on the input context with `view.sum(axis=0).run(x)`."""
        comptime assert not Self.J._flat, "finish axis operations before flattening"
        comptime rank = Xs[0].rank
        comptime d = _ScalarDType[_Inputs[*Xs].Element[Self.J]]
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

        return _visit[rank](self.job, reduce, *inputs)
