"""Ordered reductions, prefixes and independent folds over indexed rows."""

from fp.arrays._terminals import _OrderedTerms, _LeastPosition, _known_total, _position, _FoldRows, _RowSink, _require_slots
from fp.arrays.terminals import _prefix_step, _require_reduction
from fp.control import fori_loop
from fp._internal.levels import LevelLayout, _MaxPositions
from fp.algebra.protocols import Monoid
from fp.algebra._accumulation import _KeyedExtremum
from fp.algebra._parallel import ParallelMonoid, _check_parallel
from std.builtin.rebind import rebind_var, downcast
from std.utils.coord import Coord
from fp.iteration._sources import _IndexedView
from fp.iteration._views import _Reindexed, _map_independent
from fp.iteration.consumers import Fold, _Component, _StatesOf
from fp.iteration._properties import _NativeScalar, _ScalarDType
from fp.arrays._stages import stage as _stage
from ._matrix import _Dims, _row_layout, _RowOrder, _RowShape, _RowLayout
from ._placement import _Context, _each, _MetalBelow
from ._read import _each_read
from ._results import _vector_layout, _Buffer, _allocate_pair, _Storage, _Destination, _FoldStorage, _Columns, _Vectors
from ._binding import _Action, _Writer, _Resident


comptime _Group = 32


def _ordered[
    V: _IndexedView & Copyable, D: _Destination, O: AnyType, //, gpu: Bool, P: ParallelMonoid,
    prefixes: Bool, reverse: Bool = False, exclusive: Bool = False,
    Storage: _Columns = _Storage[P.Algebra.Value],
](ctx: _Context, view: V, shape: _RowShape, var width: Int, sums: D, output: O) raises:
    _check_parallel[P]()
    var rows = shape.rows
    comptime T = downcast[P.Algebra.Value, Copyable & Deinitable]
    comptime Terms = _OrderedTerms[P, T, reverse]
    comptime assert V.Element == P.Algebra.Value and D.Value == T, "monoid value must match the tensor dtype"

    # A proven constant result fills the same slots as an empty row.
    var known = Optional[P.Algebra.Value]()
    comptime if not prefixes and _NativeScalar[T]:
        known = _known_total[P](view, rows)
        if known:
            width = 0
    if width == 0:
        # A product identity is a local value. Capturing a native Tuple
        # in a device closure would require a separate argument encoding.
        comptime if _NativeScalar[T]:
            var value = rebind_var[Scalar[_ScalarDType[T]]](rebind_var[T](known.take()) if known else Terms.empty())

            def fill[w: Int, alignment: Int = 1](pos: Coord) {var sums, var value}:
                sums.put(Int(pos[0]), rebind_var[D.Value](value.copy()))

            _each[gpu](ctx, rows, fill)
        else:
            def identity[w: Int, alignment: Int = 1](pos: Coord) {var sums}:
                sums.put(Int(pos[0]), rebind_var[D.Value](Terms.empty()))

            _each[gpu](ctx, rows, identity)
    var plan = LevelLayout[_Group, _MaxPositions](width)

    def run[W: _Buffer](var work: W) raises {imm}:
        # Totals never touch the emission buffer. In that specialization
        # the existing scratch supplies its type without a dummy allocation.
        comptime if prefixes:
            ref dst = rebind[downcast[O, _Buffer]](output)
            _levels[gpu, T, P, True, reverse, exclusive](
                ctx, view, rows, width, sums, plan, shape.order(width), dst, work
            )
        else:
            _levels[gpu, T, P, False, reverse, exclusive](
                ctx, view, rows, width, sums, plan, shape.order(width), work, work
            )

    _ = Storage.allocate(ctx, _vector_layout(max(1, plan.rows * rows)), run)


def _levels[
    V: _IndexedView & Copyable, D: _Destination, O: _Buffer, W: _Buffer,
    //, gpu: Bool, T: Copyable & Deinitable, P: ParallelMonoid,
    prefixes: Bool, reverse: Bool, exclusive: Bool,
](
    ctx: _Context, view: V, rows: Int, width: Int, sums: D,
    plan: LevelLayout[_Group, _MaxPositions], order: _RowOrder, dst: O, work: W,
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
            var start = group * _Group
            comptime leaf_input = conforms_to(A, _IndexedView)

            @inline(.always)
            def advance(var i: Int, var acc: T) {imm} -> T:
                var at: Int
                var item: T
                comptime if leaf_input:
                    at = order._read(row * width + _position[reverse](i, width))
                    ref inputs = rebind[downcast[A, _IndexedView]](src)
                    item = rebind_var[T](inputs._read(at))
                else:
                    comptime assert A == NoneType
                    at = base + offset + i
                    item = rebind_var[T](work.get(at))

                comptime if prefixes:
                    # Only leaves emit user prefixes. Parents must include
                    # their own group in the offset passed to the next one.
                    var (total, emitted) = _prefix_step[P, T, reverse, leaf_input and exclusive](acc^, item^)
                    comptime if leaf_input:
                        dst.put(at, rebind_var[O.Value](emitted^))
                    else:
                        work.put(at, rebind_var[W.Value](emitted^))
                    return total^
                else:
                    return Terms.join(acc^, item^)

            var acc = fori_loop(start, min(count, start + _Group), advance, Terms.empty())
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
                        var at = order._read(row * width + _position[reverse](i, width))
                        dst.put(at, rebind_var[O.Value](Terms.join(before^, rebind_var[T](dst.get(at)))))
                    else:
                        var k = base + source + i
                        work.put(k, rebind_var[W.Value](Terms.join(before^, rebind_var[T](work.get(k)))))

            _each[gpu](ctx, count * rows, distribute)
    ctx.synchronize()


trait _PrefixWriter(_Action):
    def write_both[gpu: Bool, V: _IndexedView & Copyable, A: _Buffer, B: _Buffer](
        self, ctx: _Context, view: V, totals: A, dst: B, rows: Int, capacity: Int,
    ) raises: ...


@fieldwise_init
struct _Ordered[T: Movable & Deinitable, P: ParallelMonoid, prefixes: Bool, reverse: Bool = False, exclusive: Bool = False, rank: Int = 1](
    _Action, _Resident where not prefixes and rank == 1, _Writer where not prefixes and rank == 1,
    _PrefixWriter where prefixes,
):
    comptime Value = Self.T
    comptime exact = True
    comptime Storage = _Storage[Self.T]
    comptime Prefix = Self.Storage.Output[_RowLayout[Self.rank]]
    comptime Stored = Tuple[Self.Storage.Out, Self.Prefix] if Self.prefixes else Self.Storage.Out
    comptime Out = Self.Stored if Self.prefixes or Self.rank > 1 else Self.T
    var shape: _RowShape
    var allow_empty: Bool
    var dims: _Dims[Self.rank]

    def __init__(out self, shape: _RowShape, allow_empty: Bool) where Self.rank == 1:
        self.shape = shape
        self.allow_empty = allow_empty
        self.dims = _Dims[Self.rank]()

    def _prepare(self, n: Int) raises -> Int:
        if not self.allow_empty:
            _require_reduction(n)
        return self.shape.ordered_width(n)

    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Out:
        var values = self.resident[gpu, V](ctx, view)
        comptime if Self.prefixes or Self.rank > 1:
            return rebind_var[Self.Out](values^)
        else:
            comptime Totals = Self.Storage.Output[type_of(_vector_layout(0))]
            return rebind_var[Self.Out](Self.Storage.first(rebind[Totals](values)))

    def resident[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Stored:
        var width = self._prepare(len(view))
        var rows = _vector_layout(self.shape.rows)
        comptime if Self.prefixes:
            def fill[A: _Buffer, B: _Buffer](var totals: A, var dst: B) raises {imm}:
                self._prefix[gpu](ctx, view, width, totals, dst)

            var layout = _row_layout[Self.rank](self.dims, len(view))
            return rebind_var[Self.Stored](_allocate_pair[Self.Storage, Self.Storage](ctx, rows, layout, fill))
        else:
            def reduce[D: _Buffer](var dst: D) raises {imm}:
                _ordered[gpu, Self.P, False](ctx, view, self.shape, width, dst, None)

            return rebind_var[Self.Stored](Self.Storage.allocate(ctx, rows, reduce))

    def _prefix[V: _IndexedView & Copyable, A: _Buffer, B: _Buffer, //, gpu: Bool](
        self, ctx: _Context, view: V, width: Int, totals: A, dst: B,
    ) raises:
        comptime assert A.Value == B.Value == Self.T, "destination must match the prefix"
        _ordered[gpu, Self.P, True, Self.reverse, Self.exclusive](ctx, view, self.shape, width, totals, dst)

    def write_both[gpu: Bool, V: _IndexedView & Copyable, A: _Buffer, B: _Buffer](
        self, ctx: _Context, view: V, totals: A, dst: B, rows: Int, capacity: Int,
    ) raises:
        var width = self._prepare(len(view))
        _require_slots(self.shape.rows, rows)
        _require_slots(len(view), capacity)
        self._prefix[gpu](ctx, view, width, totals, dst)

    def write[gpu: Bool, V: _IndexedView & Copyable, D: _Buffer](
        self, ctx: _Context, view: V, capacity: Int, dst: D,
    ) raises -> Int:
        comptime assert not Self.prefixes
        var width = self._prepare(len(view))
        comptime assert D.Value == Self.T, "destination must match the reduction"
        _ordered[gpu, Self.P, False](ctx, view, self.shape, width, dst, None)
        return 1


@fieldwise_init
struct _Finish[C: Fold, make: def() thin -> C, D: _Destination](_Destination):
    comptime Value = Self.C.Acc
    var output: Self.D

    def put(self, i: Int, var value: Self.Value):
        comptime assert Self.C.Out == Self.D.Value
        var result = _Component[Self.C, Never].finish(Self.make(), value^)
        self.output.put(i, rebind_var[Self.D.Value](result^))


def _fold_error() -> Error:
    return Error("tensor row fold on Metal requires -O3")


def _require_fold[gpu: Bool]() raises:
    # At O0 Metal can skip the fold and at O1/O2 the linker can
    # fail on its kernel. Even empty rows must call start and finish.
    comptime if _MetalBelow[gpu, 3]:
        raise _fold_error()


@fieldwise_init
struct _FoldEach[C: Fold, make: def() thin -> C, parallel: AnyType](
    _Action, _RowSink, _Writer,
):
    comptime Value = Self.C.Out
    comptime Storage = _FoldStorage[Self.C]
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
        _require_fold[gpu]()
        return Int64(width)

    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Out:
        var width = self._prepare[gpu](len(view))

        def output[D: _Buffer](var dst: D) raises {imm}:
            self._fill[gpu](ctx, view, width, dst)

        return rebind_var[Self.Out](Self.Storage.allocate(ctx, _vector_layout(self.shape.rows), output))

    def write[gpu: Bool, V: _IndexedView & Copyable, D: _Buffer](
        self, ctx: _Context, view: V, capacity: Int, dst: D,
    ) raises -> Int:
        var width = self._prepare[gpu](len(view))
        _require_slots(self.shape.rows, capacity)
        self._fill[gpu](ctx, view, width, dst)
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
            comptime Scratch = downcast[_StatesOf[Self.C, _Vectors], _Columns]
            var terms = _map_independent(view.copy(), _stage[Self._term[V.Element]]())
            var result = _Finish[Self.C, Self.make, D](dst)
            _ordered[gpu, P, False, Storage=Scratch](ctx, terms, self.shape, Int(width), result, None)
        else:
            def reduce_row[A: _IndexedView](row: Int, src: A) {var dst, var width}:
                var value = _FoldRows[Self.C, Self.make]._at(src, row, Int(width))
                dst.put(row, rebind_var[D.Value](value^))

            if self.shape.inner != 1:
                var column = _Reindexed(view.copy(), self.shape.order(Int(width)))
                _each_read[gpu](ctx, self.shape.rows, column, reduce_row)
            else:
                _each_read[gpu](ctx, self.shape.rows, view, reduce_row)
            ctx.synchronize()


# NuMax 0.5's arg reductions can return position zero on Metal at O0.
# Use the same stable key order as iterator extrema. The missing-position
# sentinel gives the semigroup an identity without reserving a key value.
struct _Winner[d: DType, largest: Bool](Monoid, ParallelMonoid):
    comptime Algebra = Self
    comptime Order = _KeyedExtremum[Int64, Scalar[Self.d], not Self.largest]
    comptime Value = Self.Order.Value

    @staticmethod
    def candidate(var i: Int, var key: Scalar[Self.d]) -> Self.Value:
        return (Int64(i), key)

    @staticmethod
    def empty() -> Self.Value:
        return (_LeastPosition.empty(), Scalar[Self.d](0))

    @staticmethod
    def combine(var left: Self.Value, var right: Self.Value) -> Self.Value:
        if left[0] == _LeastPosition.empty():
            return right^
        if right[0] == _LeastPosition.empty():
            return left^
        return Self.Order.combine(left^, right^)
