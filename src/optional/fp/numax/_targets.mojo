"""Resolve the same natural result as the host job on borrowed tensor inputs."""

from fp.arrays._plan import ArrayJob, _Natural, _Node
from fp.arrays._terminals import Reduction, Prefix, Compact, _GuardRequest, _require_slots
from fp.algebra._parallel import ParallelMonoid
from fp.iteration._properties import _ScalarDType
from fp.iteration._sources import _IndexedView
from fp.callables.protocols import Unary
from fp.iteration.consumers import Fold
from numax.core import TensorLike
from numax.core.tensor import Dynamic, empty_dyn
from std.builtin.rebind import downcast, rebind_var
from ._binding import _run, _Inputs, _Action, _Writer
from ._placement import _Context, _destination
from ._ordered import _Ordered
from ._scan import _FoldEach
from ._selection import _matches, _project, _count
from ._read import _dense


@fieldwise_init
struct _Length(_Action, Defaultable):
    comptime Out = Int

    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Int:
        return len(view)


@fieldwise_init
struct _Write[d: DType](_Action, Defaultable):
    comptime Out = Dynamic[Self.d, 1]

    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Out:
        return rebind_var[Self.Out](_dense[gpu](ctx, view))


@fieldwise_init
struct _Select[P: Unary & Copyable, F: Unary & Copyable, compact: Bool](_Action, _Writer where compact):
    comptime Out = Dynamic[_ScalarDType[Self.F.Out], 1] if Self.compact else Int
    var predicate: Self.P
    var projection: Self.F

    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Out:
        comptime if Self.compact:
            var matches = _matches[gpu](ctx, view, self.predicate, self.projection)
            var result = empty_dyn[_ScalarDType[Self.F.Out], 1](matches.size, ctx=ctx)
            _project[gpu](ctx, view, matches, self.projection, result)
            return rebind_var[Self.Out](result^)
        else:
            return _count[gpu](ctx, view, self.predicate, self.projection)

    def write[gpu: Bool, V: _IndexedView & Copyable, O: TensorLike](
        self, ctx: _Context, view: V, mut out: O,
    ) raises -> Int:
        comptime assert Self.compact
        # As for a host span, reserve the worst case before testing any item.
        _require_slots(len(view), out.size())
        var matches = _matches[gpu](ctx, view, self.predicate, self.projection)
        _project[gpu](ctx, view, matches, self.projection, out)
        return matches.size


struct _Targets[N: _Node, *Xs: TensorLike](_Natural):
    comptime Result[M: _Node] = _Inputs[*Self.Xs].Result[M]
    comptime d = Self.Result[Self.N]
    comptime Length = _Length
    comptime Write[M: _Node] = _Write[Self.Result[M]]
    comptime Keep[P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest] = _Select[P, F, T == Compact]

    @staticmethod
    def keep[P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest](
        predicate: P, projection: F, request: T,
    ) -> Self.Keep[P, F, T]:
        return Self.Keep[P, F, T](predicate.copy(), projection.copy())

    comptime Folded[C: Fold, make: def() thin -> C] = _FoldEach[C, make]

    comptime Total[P: ParallelMonoid] = _Ordered[Self.d, P, False]
    comptime Prefixes[P: ParallelMonoid, reverse: Bool, exclusive: Bool] = _Ordered[Self.d, P, True, reverse, exclusive]

    @staticmethod
    def total[P: ParallelMonoid](request: Reduction[P], allow_empty: Bool) -> Self.Total[P]:
        return Self.Total[P](1, allow_empty, 0)

    @staticmethod
    def prefixes[P: ParallelMonoid, reverse: Bool, exclusive: Bool](
        request: Prefix[P, reverse, exclusive],
    ) -> Self.Prefixes[P, reverse, exclusive]:
        return Self.Prefixes[P, reverse, exclusive](request.rows, True, 0)


def _natural[J: ArrayJob, *Xs: TensorLike](
    job: J, *inputs: *Xs,
) raises -> J._Default[_Targets[J._Parent, *Xs]].Out:
    comptime Target = _Targets[J._Parent, *Xs]
    var action = job._natural[Target]()
    comptime A = downcast[type_of(action), _Action]
    return rebind_var[J._Default[Target].Out](_apply[False](job._producer(), rebind[A](action), *inputs))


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
    _destination(out, *inputs)
    var action = job._natural[_Targets[J._Parent, *Xs]]()
    comptime A = downcast[type_of(action), _Writer]

    def consume[gpu: Bool, V: _IndexedView & Copyable](
        ctx: _Context, view: V,
    ) raises {imm action, mut out} -> Int:
        return rebind[A](action).write[gpu, V, O](ctx, view, out)

    return _run[False](job._producer(), consume, *inputs)
