"""Resolve the same natural result as the host job on borrowed tensor inputs."""

from fp.arrays._plan import ArrayJob, _PairTargets, _Natural, _Node
from fp.arrays._terminals import _flag, Reduction, Prefix, Compact, _GuardRequest, _require_slots
from fp.algebra._parallel import ParallelMonoid
from fp.iteration._properties import _ScalarDType, _NativeScalar
from fp.iteration._sources import _IndexedView
from fp.callables.protocols import Unary
from fp.iteration.consumers import Fold
from numax.core import TensorLike, is_row_major
from numax.core.tensor import Dynamic
from std.builtin.device_passable import DevicePassable
from std.builtin.rebind import downcast, rebind_var
from fp.arrays._expression import ArrayBinding
from ._binding import _Template, _run, _visit, _Inputs, _Action, _Writer, _Resident
from ._placement import _Context, _destination, _domain, _constant
from ._matrix import _RowShape, _Dims, _RowLayout, _dimensions
from ._results import _Column, _Buffer, _Storage, _Product, _Columns, _vector_layout
from ._ordered import _Ordered, _FoldEach
from ._selection import _matches, _project, _count, _gather
from ._read import _each_read, _dense, _materialize
from layout import TensorLayout, row_major
from ._binding import _tile
from fp.iteration._evaluation import _Evaluation
from fp.iteration._views import _map_independent
from fp.functions import merge


@fieldwise_init
struct _Length(_Resident, Defaultable):
    comptime Stored = Dynamic[.int64, 1]

    def resident[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Stored:
        return _constant[gpu](ctx, Int64(len(view)))

    comptime Out = Int

    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Int:
        return len(view)


trait _Dense(_Action):
    comptime Storage: _Columns
    comptime Out = Self.Storage.Out

    def render[gpu: Bool, V: _IndexedView & Copyable, Layout: TensorLayout](
        self, ctx: _Context, view: V, layout: Layout,
    ) raises -> Self.Storage.Output[Layout]: ...

    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Out:
        var layout = _vector_layout(len(view))
        return rebind_var[Self.Out](self.render[gpu, V, type_of(layout)](ctx, view, layout))


@fieldwise_init
struct _Write[T: Movable & Deinitable](_Dense, Defaultable):
    comptime Storage = _Storage[Self.T]

    def render[gpu: Bool, V: _IndexedView & Copyable, Layout: TensorLayout](
        self, ctx: _Context, view: V, layout: Layout,
    ) raises -> Self.Storage.Output[Layout]:
        return _materialize[gpu, Self.Storage](ctx, view, layout)


comptime _Rendering[J: ArrayJob, *Xs: TensorLike] = downcast[J._Default[_Targets[J._Parent, *Xs]], _Dense]
# A padded input cannot lend its layout to an allocation of size()
# elements. Keep static dense layouts and compact every other output.
comptime _OutputLayout[N: _Node, X: TensorLike] = (
    X.LayoutType if is_row_major[X] and not N._changed else _RowLayout[1 if N._flat else X.rank]
)


comptime _DenseOutput[J: ArrayJob, *Xs: TensorLike] = (
    _Rendering[J, *Xs].Out if Xs[0].rank == 1 else _Rendering[J, *Xs].Storage.Output[_OutputLayout[J._Parent, Xs[0]]]
)


def _render[J: ArrayJob, *Xs: TensorLike](job: J, *inputs: *Xs) raises -> _DenseOutput[J, *Xs]:
    comptime Out = _DenseOutput[J, *Xs]
    comptime if Xs[0].rank == 1:
        return rebind_var[Out](_natural(job, *inputs))
    else:
        var action = job._natural[_Targets[J._Parent, *Xs]]()
        return rebind_var[Out](_shaped(job._producer(), rebind[_Rendering[J, *Xs]](action), *inputs))


def _shaped[N: _Node, A: _Dense, *Xs: TensorLike](
    node: N, action: A, *inputs: *Xs,
) raises -> A.Storage.Output[_OutputLayout[N, Xs[0]]]:
    comptime rank = Xs[0].rank
    comptime L = _OutputLayout[N, Xs[0]]
    var original = inputs[0].tile().layout

    def consume[gpu: Bool, V: _IndexedView & Copyable](
        ctx: _Context, view: V, dims: _Dims[rank],
    ) raises {imm original, imm action} -> A.Storage.Output[L]:
        var layout: L
        comptime if N._flat:
            layout = rebind_var[L](_vector_layout(len(view)))
        elif is_row_major[Xs[0]] and not N._changed:
            layout = rebind_var[L](original)
        else:
            layout = rebind_var[L](row_major(dims))
        return action.render[gpu, V, L](ctx, view, layout)

    return _visit[rank](node, consume, *inputs)


@fieldwise_init
struct _Select[P: Unary & Copyable, F: Unary & Copyable, compact: Bool](_Action, _Writer where compact, _Resident where not compact):
    comptime Stored = Dynamic[.int32, 1]

    def resident[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Stored:
        return _count[gpu, True](ctx, view, self.predicate)

    comptime Out = _Storage[Self.F.Out].Out if Self.compact else Int
    var predicate: Self.P
    var projection: Self.F

    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Out:
        comptime if Self.compact:
            var matches = _matches[gpu](ctx, view, self.predicate)
            return rebind_var[Self.Out](_gather[gpu](ctx, view, matches, self.projection))
        else:
            return _count[gpu](ctx, view, self.predicate)

    def write[gpu: Bool, V: _IndexedView & Copyable, O: TensorLike](
        self, ctx: _Context, view: V, mut out: O,
    ) raises -> Int:
        comptime assert Self.compact
        # As for a host span, reserve the worst case before testing any item.
        _require_slots(len(view), out.size())
        var matches = _matches[gpu](ctx, view, self.predicate)
        _project[gpu](ctx, view, matches, self.projection, out)
        return matches.size


@fieldwise_init
struct _Fork[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool](_Dense):
    # Keep branch result types visible to generic callers before specialization.
    comptime Storage = _Product[_Storage[Self.L.Out], _Storage[Self.R.Out]]
    var left: Self.L
    var right: Self.R

    def render[gpu: Bool, V: _IndexedView & Copyable, Layout: TensorLayout](
        self, ctx: _Context, view: V, layout: Layout,
    ) raises -> Self.Storage.Output[Layout]:
        comptime assert V.Element == Self.L.Arg == Self.R.Arg
        comptime assert _NativeScalar[V.Element]
        comptime if _Evaluation[2, Self.expensive].Store:
            var shared = rebind_var[Dynamic[_ScalarDType[V.Element], 1]](_dense[gpu](ctx, view))
            return self._outputs[gpu](ctx, _tile(shared), layout)
        else:
            return self._outputs[gpu](ctx, view, layout)

    def _outputs[V: _IndexedView & Copyable, Layout: TensorLayout, //, gpu: Bool](
        self, ctx: _Context, view: V, layout: Layout,
    ) raises -> Self.Storage.Output[Layout]:
        # Only a local pair is needed. Each branch has its own native
        # dtype and its own allocation on the input context.
        comptime assert Self.L.Arg == Self.R.Arg and conforms_to(Self.L.Arg, Copyable)
        comptime assert Self.L.Error == Never and Self.R.Error == Never
        var pair = merge(self.left.copy(), self.right.copy())
        comptime assert V.Element == type_of(pair).Arg and type_of(pair).Error == Never
        var both = _map_independent(view.copy(), pair^)

        return _materialize[gpu, Self.Storage](ctx, both, layout)


# Resolve the next job against the logical projection. Only the real
# invocation borrows the position buffer and the remaining tensor slots.
comptime _Targets[N: _Node, *Xs: TensorLike] = _Bindings[N, *Xs.Map[_Template]()]


struct _Bindings[N: _Node, *Bs: ArrayBinding & Copyable](_Natural, _PairTargets):
    comptime _Slot[S: _Node, i: Int]: ArrayBinding & Copyable = (
        downcast[S.Bound[*Self.Bs], ArrayBinding & Copyable] if i == 0 else Self.Bs[i]
    )
    comptime Matches[M: _Node, source: _Node] = _Bindings[
        M, *TypeList.Tabulate[Self.Bs.length, Self._Slot[source, _]]()
    ]
    comptime Pair[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool] = _Fork[L, R, expensive]

    @staticmethod
    def pair[expensive: Bool, L: Unary & Copyable, R: Unary & Copyable](
        left: L, right: R,
    ) -> Self.Pair[L, R, expensive]:
        return Self.Pair[L, R, expensive](left.copy(), right.copy())

    comptime Item[M: _Node] = M.Bound[*Self.Bs].Element
    comptime Result[M: _Node] = _ScalarDType[Self.Item[M]]
    comptime Length = _Length
    comptime Write[M: _Node] = _Write[Self.Item[M]]
    comptime Keep[P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest] = _Select[P, F, T == Compact]

    @staticmethod
    def keep[P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest](
        predicate: P, projection: F, request: T,
    ) -> Self.Keep[P, F, T]:
        return Self.Keep[P, F, T](predicate.copy(), projection.copy())

    comptime Folded[C: Fold, make: def() thin -> C, parallel: AnyType] = _FoldEach[C, make, parallel]

    comptime Total[P: ParallelMonoid] = _Ordered[Self.Item[Self.N], P, False]
    comptime Prefixes[P: ParallelMonoid, reverse: Bool, exclusive: Bool] = _Ordered[Self.Item[Self.N], P, True, reverse, exclusive]

    @staticmethod
    def total[P: ParallelMonoid](request: Reduction[P], allow_empty: Bool) -> Self.Total[P]:
        return Self.Total[P](_RowShape(1), allow_empty)

    @staticmethod
    def prefixes[P: ParallelMonoid, reverse: Bool, exclusive: Bool](
        request: Prefix[P, reverse, exclusive],
    ) -> Self.Prefixes[P, reverse, exclusive]:
        return Self.Prefixes[P, reverse, exclusive](_RowShape(request.rows), True)


def _natural[J: ArrayJob, *Xs: TensorLike](
    job: J, *inputs: *Xs,
) raises -> J._Default[_Targets[J._Parent, *Xs]].Out:
    comptime Target = _Targets[J._Parent, *Xs]
    var action = job._natural[Target]()
    comptime A = downcast[type_of(action), _Action]
    return rebind_var[J._Default[Target].Out](_apply[False](job._producer(), rebind[A](action), *inputs))


comptime _Retained[J: ArrayJob, *Xs: TensorLike] = downcast[J._Default[_Targets[J._Parent, *Xs]], _Resident]


def _resident[J: ArrayJob, *Xs: TensorLike](job: J, *inputs: *Xs) raises -> _Retained[J, *Xs].Stored:
    comptime A = _Retained[J, *Xs]
    var action = job._natural[_Targets[J._Parent, *Xs]]()

    def consume[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises {imm action} -> A.Stored:
        return rebind[A](action).resident[gpu, V](ctx, view)

    return _run[False](job._producer(), consume, *inputs)


def _apply[dense: Bool, N: _Node, A: _Action, *Xs: TensorLike](
    node: N, action: A, *inputs: *Xs,
) raises -> A.Out:

    def consume[gpu: Bool, V: _IndexedView & Copyable](
        ctx: _Context, view: V,
    ) raises {imm action} -> A.Out:
        return action.run[gpu, V](ctx, view)

    return _run[dense](node, consume, *inputs)


def _into[J: ArrayJob, O: TensorLike, *Xs: TensorLike](
    job: J, mut out: O, *inputs: *Xs,
) raises -> Int:
    _destination[False](out, *inputs)
    var action = job._natural[_Targets[J._Parent, *Xs]]()
    comptime A = downcast[type_of(action), _Writer]

    def consume[gpu: Bool, V: _IndexedView & Copyable](
        ctx: _Context, view: V,
    ) raises {imm action, mut out} -> Int:
        return rebind[A](action).write[gpu, V, O](ctx, view, out)

    return _run[False](job._producer(), consume, *inputs)


comptime _OptionalOutput[d: DType] = Tuple[Dynamic[.int32, 1], Dynamic[d, 1]]
comptime _Found[T: Movable & Deinitable] = Tuple[Dynamic[.int32, 1], _Storage[T].Out]


# Both calculated endpoints and a resident winning index use this
# single read. In particular, do not project a missing or losing item.
def _lookup[
    N: _Node, F: DevicePassable & ImplicitlyCopyable & RegisterPassable & def(Int) -> Int64,
    *Xs: TensorLike,
](node: N, position: F, *inputs: *Xs) raises -> _Found[_Inputs[*Xs].Element[N]]:
    comptime T = _Inputs[*Xs].Element[N]
    comptime Out = _Found[T]
    comptime Storage = _Product[_Column[Int32], _Storage[T]]

    def consume[gpu: Bool, V: _IndexedView & Copyable](
        ctx: _Context, view: V,
    ) raises {imm position} -> Out:
        def output[D: _Buffer](var dst: D) raises {imm}:
            def choose[A: _IndexedView](i: Int, src: A) {var dst, var position}:
                var at = position(len(src))
                var present = at >= 0 and at < Int64(len(src))
                if present:
                    dst.put(i, rebind_var[D.Value]((Int32(1), src._read(Int(at)))))
                else:
                    dst.put(i, rebind_var[D.Value](Storage.blank()))

            _each_read[gpu](ctx, 1, view, choose)
            ctx.synchronize()

        return rebind_var[Out](Storage.allocate(ctx, _vector_layout(1), output))

    return _run[False](node, consume, *inputs)


def _winner[N: _Node, *Xs: TensorLike](
    node: N, indices: Dynamic[.int64, 1], *inputs: *Xs,
) raises -> _Found[_Inputs[*Xs].Element[N]]:
    var index = indices.tile()

    def selected(n: Int) {var index} -> Int64:
        return index[0]

    return rebind_var[_Found[_Inputs[*Xs].Element[N]]](_lookup(node, selected, *inputs))


def _presence[empty: Bool, N: _Node, *Xs: TensorLike](
    node: N, *inputs: *Xs,
) raises -> Dynamic[.int32, 1]:
    def consume[gpu: Bool, V: _IndexedView & Copyable](
        ctx: _Context, view: V,
    ) raises {} -> Dynamic[.int32, 1]:
        return _constant[gpu](ctx, _flag((len(view) == 0) == empty))

    return _run[False](node, consume, *inputs)
