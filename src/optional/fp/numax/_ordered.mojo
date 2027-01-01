"""Ordered reductions, prefixes and independent folds over indexed rows."""

from fp.arrays._terminals import _OrderedTerms, _known_total, _position, _FoldRows, _RowSink, _require_slots
from fp.arrays.terminals import _require_reduction
from fp._internal.levels import LevelLayout, _MaxPositions
from fp.algebra._parallel import ParallelMonoid, _check_parallel
from std.builtin.rebind import rebind_var, downcast
from std.utils.coord import Coord
from fp.iteration._sources import _IndexedView
from fp.iteration._views import _Reindexed, _map_independent
from fp.iteration.consumers import Fold, _FormOf, _Component
from fp.iteration._properties import _NativeScalar, _ScalarDType
from fp.arrays._stages import stage as _stage
from fp.callables._static import _ScalarFields
from numax.core.tensor import Dynamic, empty_dyn
from ._matrix import _row_layout, _RowLayout, _RowShape, _RowValues
from ._placement import _Context, _each, _scalar_destination, _MetalBelow
from ._read import _each_read
from ._results import _vector_layout, _Buffer, _allocate_pair, _Storage, _Destination, _Cell, _Columns, _Vectors
from ._binding import _Action, _Writer
from numax.core import TensorLike


comptime _Group = 32


def _ordered[
    V: _IndexedView & Copyable, D: _Destination, //, gpu: Bool, d: DType, P: ParallelMonoid,
    prefixes: Bool, reverse: Bool = False, exclusive: Bool = False, matrix: Bool = False,
](ctx: _Context, view: V, rows: Int, var width: Int, sums: D) raises -> _RowValues[d, matrix]:
    _check_parallel[P]()
    comptime T = Scalar[d]
    comptime Terms = _OrderedTerms[P, T, reverse]
    comptime assert P.Algebra.Value == T, "monoid value must match the tensor dtype"
    comptime assert V.Element == T and D.Value == T

    # A proven constant result fills the same slots as an empty row.
    var known = Optional[P.Algebra.Value]()
    comptime if not prefixes:
        known = _known_total[P](view, rows)
        if known:
            width = 0
    if width == 0:
        var value = rebind_var[T](known.take()) if known else Terms.empty()

        def fill[w: Int, alignment: Int = 1](pos: Coord) {var sums, var value}:
            sums.put(Int(pos[0]), rebind_var[D.Value](value.copy()))

        _each[gpu](ctx, rows, fill)
    var plan = LevelLayout[_Group, _MaxPositions](width)
    comptime Storage = _Storage[T]

    def run[O: _Buffer, W: _Buffer](var dst: O, var work: W) raises {imm}:
        _levels[gpu, T, P, prefixes, reverse, exclusive](
            ctx, view, rows, width, sums, plan, dst, work
        )

    var (output, scratch) = _allocate_pair[Storage, Storage](
        ctx, _row_layout[matrix](rows, width if prefixes else 0),
        _vector_layout(max(1, plan.rows * rows)), run,
    )
    _ = scratch^
    return rebind_var[_RowValues[d, matrix]](output^)


def _levels[
    V: _IndexedView & Copyable, D: _Destination, O: _Buffer, W: _Buffer,
    //, gpu: Bool, T: Copyable & Deinitable, P: ParallelMonoid,
    prefixes: Bool, reverse: Bool, exclusive: Bool,
](
    ctx: _Context, view: V, rows: Int, width: Int, sums: D,
    plan: LevelLayout[_Group, _MaxPositions], dst: O, work: W,
) raises:
    comptime Terms = _OrderedTerms[P, T, reverse]
    comptime assert T == D.Value == O.Value == W.Value
    var stride = plan.rows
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

        # Only level zero needs the original view and its device encoder.
        # Subsequent levels operate on disjoint groups in scratch.
        @inline(.always)
        def local[A: AnyType](task: Int, src: A) {var}:
            var count = Int(active)
            var width = Int(extent)
            var stride = Int(pitch)
            var ngroups = Int(groups)
            var offset = Int(source)
            var row, group = divmod(task, ngroups)
            var base = row * stride
            var acc = Terms.empty()
            var start = group * _Group
            for i in range(start, min(count, start + _Group)):
                comptime if conforms_to(A, _IndexedView):
                    var at = row * width + _position[reverse](i, width)
                    ref inputs = rebind[downcast[A, _IndexedView]](src)
                    var next = Terms.join(acc.copy(), rebind_var[T](inputs._read(at)))
                    comptime if prefixes:
                        dst.put(at, rebind_var[O.Value](acc.copy() if exclusive else next.copy()))
                    acc = next^
                else:
                    comptime assert A == NoneType
                    var k = base + offset + i
                    acc = Terms.join(acc^, rebind_var[T](work.get(k)))
                    comptime if prefixes:
                        work.put(k, rebind_var[W.Value](acc.copy()))
            if groups == 1:
                sums.put(row, rebind_var[D.Value](acc^))
            else:
                work.put(base + Int(target) + group, rebind_var[W.Value](acc^))

        var tasks = Int(groups) * rows
        if level == 0:
            def leaf[A: _IndexedView](task: Int, src: A) {var local}:
                local(task, src)

            _each_read[gpu](ctx, tasks, view, leaf)
        else:
            def parent[w: Int, alignment: Int = 1](pos: Coord) {var local}:
                local[NoneType](Int(pos[0]), None)

            _each[gpu](ctx, tasks, parent)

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
                    var before = rebind_var[T](work.get(base + target + group - 1))
                    if source < 0:
                        var at = row * width + _position[reverse](i, width)
                        dst.put(at, rebind_var[O.Value](Terms.join(before^, rebind_var[T](dst.get(at)))))
                    else:
                        var k = base + source + i
                        work.put(k, rebind_var[W.Value](Terms.join(before^, rebind_var[T](work.get(k)))))

            _each[gpu](ctx, count * rows, distribute)
    ctx.synchronize()


@fieldwise_init
struct _ByColumn(_IndexedView, _ScalarFields):
    # In the transposed domain, a row is one original column.
    comptime Element = Int
    var rows: Int64
    var width: Int64

    def __len__(self) -> Int:
        return Int(self.rows * self.width)

    @inline(.always)
    def _read(self, i: Int) -> Int:
        var n = max(1, Int(self.width))
        return (i % n) * Int(self.rows) + i // n


struct _Ordered[d: DType, P: ParallelMonoid, prefixes: Bool, reverse: Bool = False, exclusive: Bool = False, matrix: Bool = False](_Action, _Writer where not prefixes and not matrix):
    comptime Totals = Dynamic[Self.d, 1]
    comptime Out = Tuple[Self.Totals, _RowValues[Self.d, Self.matrix]] if Self.prefixes else (
        Self.Totals if Self.matrix else Scalar[Self.d]
    )
    var shape: _RowShape
    var allow_empty: Bool
    var axis: Int

    def __init__(out self, shape: _RowShape, allow_empty: Bool, axis: Int = 1):
        self.shape = shape
        self.allow_empty = allow_empty
        self.axis = axis

    def _prepare(self, n: Int) raises -> Int:
        if not self.allow_empty:
            _require_reduction(n)
        return self.shape.ordered_width(n)

    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Out:
        var width = self._prepare(len(view))
        var totals = empty_dyn[Self.d, 1](self.shape.rows, ctx=ctx)
        comptime if Self.matrix and not Self.prefixes:
            if self.axis == 0:
                var indices = _ByColumn(Int64(self.shape.rows), Int64(width))
                var columns = _Reindexed(view.copy(), indices^)
                _ = _ordered[gpu, Self.d, Self.P, False](ctx, columns, self.shape.rows, width, _Cell(totals.tile()))
                return rebind_var[Self.Out](totals^)
        var output = _ordered[gpu, Self.d, Self.P, Self.prefixes, Self.reverse, Self.exclusive, Self.matrix](
            ctx, view, self.shape.rows, width, _Cell(totals.tile())
        )
        comptime if Self.prefixes:
            return rebind_var[Self.Out]((totals^, output^))
        elif Self.matrix:
            return rebind_var[Self.Out](totals^)
        else:
            return rebind_var[Self.Out](totals[0])

    def write[gpu: Bool, V: _IndexedView & Copyable, O: TensorLike](
        self, ctx: _Context, view: V, mut out: O,
    ) raises -> Int:
        comptime assert not Self.prefixes
        var width = self._prepare(len(view))
        comptime assert O.dtype == Self.d, "destination must match the reduction"
        _scalar_destination(out)
        _ = _ordered[gpu, Self.d, Self.P, False](ctx, view, self.shape.rows, width, _Cell(out.tile()))
        return 1


@fieldwise_init
struct _Finish[C: Fold, make: def() thin -> C, D: _Destination](_Destination):
    comptime Value = Self.C.Acc
    var output: Self.D

    def put(self, i: Int, var value: Self.Value):
        comptime assert Self.C.Out == Self.D.Value
        var result = _Component[Self.C, Never].finish(Self.make(), value^)
        self.output.put(i, rebind_var[Self.D.Value](result^))


@fieldwise_init
struct _FoldEach[C: Fold, make: def() thin -> C, parallel: AnyType](
    _Action, _RowSink, _Writer where _NativeScalar[C.Out],
):
    comptime Storage = downcast[_FormOf[Self.C, _Vectors], _Columns]
    comptime Out = Self.Storage.Out
    var shape: _RowShape

    def __init__(out self, rows: Int):
        self.shape = _RowShape(rows)

    def _prepare[gpu: Bool](self, n: Int) raises -> Int64:
        var width: Int
        comptime if Self.parallel != NoneType:
            width = self.shape.ordered_width(n)
        else:
            width = self.shape.width(n)
        # At O0 Metal can skip the fold and at O1/O2 the linker can
        # fail on its kernel. Even empty rows must call start and finish.
        comptime if _MetalBelow[gpu, 3]:
            raise Error("tensor row fold on Metal requires -O3")
        return Int64(width)

    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Out:
        var width = self._prepare[gpu](len(view))

        def output[D: _Buffer](var dst: D) raises {imm}:
            self._fill[gpu](ctx, view, width, dst)

        return rebind_var[Self.Out](Self.Storage.allocate(ctx, _vector_layout(self.shape.rows), output))

    def write[gpu: Bool, V: _IndexedView & Copyable, O: TensorLike](
        self, ctx: _Context, view: V, mut out: O,
    ) raises -> Int:
        var width = self._prepare[gpu](len(view))
        _require_slots(self.shape.rows, out.size())
        self._fill[gpu](ctx, view, width, _Cell(out.tile()))
        return self.shape.rows

    # A singleton summary reuses the consumer's own transformations.
    # Final mappings belong only to the write of the completed row.
    comptime Part = _Component[Self.C, Never]

    @staticmethod
    def _term[T: Movable & Deinitable](var x: T) -> Self.C.Acc:
        var c = Self.make()
        var acc = Self.Part.start(c)
        comptime if T == Self.C.Input:
            return Self.Part.step(c, acc^, rebind[Self.C.Input](x))
        else:
            comptime assert T == Optional[Self.C.Input], "row fold input must match the producer"
            ref present = rebind[Optional[Self.C.Input]](x)
            if present:
                return Self.Part.step(c, acc^, present.value())
            return acc^

    def _fill[V: _IndexedView & Copyable, D: _Destination, //, gpu: Bool](
        self, ctx: _Context, view: V, width: Int64, dst: D,
    ) raises:
        comptime assert D.Value == Self.C.Out, "destination must match the consumer result"
        comptime if _MetalBelow[gpu, 3]:
            pass
        elif Self.parallel != NoneType:
            comptime P = downcast[Self.parallel, ParallelMonoid]
            comptime d = _ScalarDType[Self.C.Acc]
            comptime assert Self.C.Acc == Scalar[d]
            var terms = _map_independent(view.copy(), _stage[Self._term[V.Element]]())
            var result = _Finish[Self.C, Self.make, D](dst)
            _ = _ordered[gpu, d, P, False](ctx, terms, self.shape.rows, Int(width), result)
        else:
            def reduce_row[A: _IndexedView](row: Int, src: A) {var dst, var width}:
                var value = _FoldRows[Self.C, Self.make]._at(src, row, Int(width))
                dst.put(row, rebind_var[D.Value](value^))

            _each_read[gpu](ctx, self.shape.rows, view, reduce_row)
            ctx.synchronize()
