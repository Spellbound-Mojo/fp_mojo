"""Ordered scalar monoids over contiguous NuMax vectors."""

from fp.arrays._terminals import Reduction, _RowRequest, _RowTargets, _Result, Prefix, _width, _position
from fp.arrays.terminals import _require_reduction
from fp._internal.levels import LevelLayout, _MaxPositions
from fp.algebra._parallel import ParallelMonoid, _check_parallel
from fp.algebra._accumulation import _Combine
from fp.algebra.protocols import _start_as, _combine_as
from std.builtin.rebind import downcast, rebind_var
from std.utils.coord import Coord
from fp.arrays._plan import _Node
from fp.iteration._sources import _IndexedView
from max.gpu.host import DeviceContext
from numax.core import TensorLike
from numax.core.tensor import Dynamic, empty_dyn
from ._placement import _each
from ._read import _each_read
from ._binding import _run, _Inputs


comptime _Group = 32


def _ordered[
    V: _IndexedView & Copyable, //, gpu: Bool, d: DType, P: ParallelMonoid, prefixes: Bool, reverse: Bool = False, exclusive: Bool = False,
](ctx: DeviceContext.Unknown, view: V, rows: Int) raises -> Tuple[Dynamic[d, 1], Dynamic[d, 1]]:
    _check_parallel[P]()
    comptime T = Scalar[d]
    comptime K = _Combine[P.Algebra]
    comptime assert K.Acc == T, "monoid value must match the tensor dtype"
    comptime assert K.Error == Never
    comptime assert V.Element == T
    var width = _width(len(view), rows)
    if len(view) > _MaxPositions or rows > _MaxPositions:
        raise Error("ordered tensor exceeds the supported range")

    def identity() -> T:
        return rebind_var[T](_start_as[Never, K]())

    def join(left: T, right: T) -> T:
        var a = rebind_var[K.Acc](left)
        var b = rebind_var[K.Acc](right)
        comptime if reverse:
            return rebind_var[T](_combine_as[Never, K](b^, a^))
        else:
            return rebind_var[T](_combine_as[Never, K](a^, b^))

    var plan = LevelLayout[_Group, _MaxPositions, False](width)
    var totals = empty_dyn[d, 1](rows, ctx=ctx)
    var output = empty_dyn[d, 1](len(view) if prefixes else 0, ctx=ctx)
    var scratch = empty_dyn[d, 1](max(1, plan.rows * rows), ctx=ctx)
    var sums = totals.tile()
    var dst = output.tile()
    var work = scratch.tile()
    var stride = plan.rows

    def empty[w: Int, alignment: Int = 1](pos: Coord) {var sums}:
        sums[Int(pos[0])] = identity()

    if width == 0:
        _each[gpu](ctx, rows, empty)
    # Each group summarizes a contiguous interval. Higher levels
    # replace the finished group totals with inclusive prefixes.
    for level in range(len(plan)):
        # The device closure encodes fixed-width fields. Convert to
        # native indexing types inside the task on both targets.
        var active = Int64(plan.levels[level].count)
        var groups = Int64(plan.levels[level].groups)
        var source = Int64(plan.levels[level].source)
        var target = Int64(plan.levels[level].target)
        var pitch = Int64(stride)
        var extent = Int64(width)

        def local[A: _IndexedView](task: Int, src: A) {var}:
            var count = Int(active)
            var width = Int(extent)
            var stride = Int(pitch)
            var ngroups = Int(groups)
            var offset = Int(source)
            var row = task // ngroups
            var group = task % ngroups
            var base = row * stride
            var acc = identity()
            var start = group * _Group
            for i in range(start, min(count, start + _Group)):
                if offset < 0:
                    var at = row * width + _position[reverse](i, width)
                    var next = join(acc, rebind_var[T](src._read(at)))
                    comptime if prefixes:
                        dst[at] = acc if exclusive else next
                    acc = next
                else:
                    var k = base + offset + i
                    acc = join(acc, work[k])
                    comptime if prefixes:
                        work[k] = acc
            if groups == 1:
                sums[row] = acc
            else:
                work[base + Int(target) + group] = acc

        _each_read[gpu](ctx, Int(groups) * rows, view, local)

    comptime if prefixes:
        # Propagate the preceding group's inclusive total to each
        # child. Reverse traversal still combines in input order.
        for level in range(len(plan) - 2, -1, -1):
            var count = plan.levels[level].count
            var source = plan.levels[level].source
            var target = plan.levels[level].target

            def distribute[w: Int, alignment: Int = 1](pos: Coord) {var}:
                var task = Int(pos[0])
                var row = task // count
                var i = task % count
                var group = i // _Group
                if group:
                    var base = row * stride
                    var before = work[base + target + group - 1]
                    if source < 0:
                        var at = row * width + _position[reverse](i, width)
                        dst[at] = join(before, dst[at])
                    else:
                        var k = base + source + i
                        work[k] = join(before, work[k])

            _each[gpu](ctx, count * rows, distribute)
    ctx.synchronize()
    _ = scratch^
    return (totals^, output^)


trait _Action(_Result):
    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: DeviceContext.Unknown, view: V) raises -> Self.Out: ...


@fieldwise_init
struct _Ordered[d: DType, P: ParallelMonoid, prefixes: Bool, reverse: Bool = False, exclusive: Bool = False](_Action):
    comptime Out = Tuple[Dynamic[Self.d, 1], Dynamic[Self.d, 1]] if Self.prefixes else Scalar[Self.d]
    var rows: Int
    var allow_empty: Bool

    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: DeviceContext.Unknown, view: V) raises -> Self.Out:
        if not self.allow_empty:
            _require_reduction(len(view))
        var result = _ordered[gpu, Self.d, Self.P, Self.prefixes, Self.reverse, Self.exclusive](ctx, view, self.rows)
        comptime if Self.prefixes:
            return rebind_var[Self.Out](result^)
        else:
            return rebind_var[Self.Out](result[0][0])


struct _Targets[d: DType](_RowTargets):
    comptime Total[P: ParallelMonoid] = _Ordered[Self.d, P, False]
    comptime Prefixes[P: ParallelMonoid, reverse: Bool, exclusive: Bool] = _Ordered[Self.d, P, True, reverse, exclusive]

    @staticmethod
    def total[P: ParallelMonoid](request: Reduction[P], allow_empty: Bool) -> Self.Total[P]:
        return Self.Total[P](1, allow_empty)

    @staticmethod
    def prefixes[P: ParallelMonoid, reverse: Bool, exclusive: Bool](
        request: Prefix[P, reverse, exclusive],
    ) -> Self.Prefixes[P, reverse, exclusive]:
        return Self.Prefixes[P, reverse, exclusive](request.rows, True)


def _rows[N: _Node, R: _RowRequest, *Xs: TensorLike](
    node: N, request: R, *inputs: *Xs,
) raises -> R._Consumer[_Targets[_Inputs[*Xs].Result[N]]].Out:
    comptime Target = _Targets[_Inputs[*Xs].Result[N]]
    var action = request._resolve[Target]()
    comptime A = downcast[type_of(action), _Action]

    def consume[gpu: Bool, V: _IndexedView & Copyable](
        ctx: DeviceContext.Unknown, view: V,
    ) raises {imm action} -> A.Out:
        return rebind[A](action).run[gpu, V](ctx, view)

    return rebind_var[R._Consumer[Target].Out](_run(node, consume, *inputs))
