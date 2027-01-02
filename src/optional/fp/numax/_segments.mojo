"""Use native stable positions and the existing row consumer for variable ranges."""

from fp.arrays._jobs import Plan, _Terminal, _Query
from fp.arrays._plan import _Natural, _Node, _Input
from fp.arrays._stages import _Pass
from fp.callables.protocols import Unary
from fp.arrays._terminals import _flag, _FoldRows, _OrderedTerms, _Recurrence, _Seeded
from fp.arrays.terminals import _prefix_step
from fp.algebra._parallel import ParallelMonoid, _check_parallel
from fp.callables._static import _ScalarFields, _stage
from fp.iteration._sources import _IndexedView
from fp.iteration._properties import _ScalarDType
from fp.iteration.consumers import Fold
from numax.core import TensorLike, nonzero, argsort
from numax.core.tensor import Dynamic, empty_dyn
from std.builtin.rebind import rebind_var, downcast
from ._binding import _Tile, _tile, _Inputs, _run, _visit, _stored
from ._matrix import _shape_of, _Dims, _RowOrder
from ._scan import _check_scan, _scan_ranges, _Outputs, _seeded, _ReadSeed, _Allocate
from ._ordered import _fold_error
from ._placement import _Context, _execute, _on_host, _vector, _MetalBelow
from ._read import _dense
from ._selection import _count, _check_size, _mask, _gather, _Matches
from ._targets import _natural
from ._results import _Storage, _vector_layout, _Buffer, _Column, _Product, _FoldStorage
from fp.iteration._views import _Reindexed, _Stride, _ZipView, _map_independent


@fieldwise_init
struct _Changes[V: _IndexedView & _ScalarFields](_IndexedView, _ScalarFields):
    comptime Element = Int32
    var keys: Self.V

    def __len__(self) -> Int:
        return len(self.keys)

    def _read(self, i: Int) -> Int32:
        comptime T = downcast[Self.V.Element, Equatable & Movable & Deinitable]
        return _flag(i == 0 or rebind_var[T](self.keys._read(i - 1)) != rebind_var[T](self.keys._read(i)))


def _starts[V: _IndexedView & _ScalarFields, //, gpu: Bool](ctx: _Context, var keys: V) raises -> Dynamic[.int64, 1]:
    _check_size(len(keys))
    var flags = rebind_var[Dynamic[.int32, 1]](_dense[gpu](ctx, _Changes(keys^)))
    return nonzero[gpu=gpu](flags)


# Runs give the first position of each group. Compaction gives the
# exclusive end of each slice. Both describe half-open ranges.
@fieldwise_init
struct _Boundaries[I: _IndexedView & _ScalarFields, ends: Bool](_ScalarFields):
    var indices: Self.I
    var extent: Int64

    def start(self, i: Int) -> Int:
        comptime if Self.ends:
            if not i:
                return 0
            # A caller can retain a shallow tensor view of the offsets.
            # Keep even a modified endpoint inside the borrowed storage.
            return min(Int(self.extent), max(0, Int(rebind_var[Int32](self.indices._read(i - 1)))))
        else:
            return Int(rebind_var[Int64](self.indices._read(i))) if i < len(self.indices) else Int(self.extent)

    def interval(self, i: Int) -> Tuple[Int, Int]:
        var first = self.start(i)
        return (first, max(0, self.start(i + 1) - first))


@fieldwise_init
struct _Slices[I: _IndexedView & _ScalarFields, V: _IndexedView & _ScalarFields, C: Fold, make: def() thin -> C](
    _IndexedView, _ScalarFields,
):
    comptime Element = Self.C.Out
    var ends: _Boundaries[Self.I, True]
    var values: Self.V

    def __len__(self) -> Int:
        return len(self.ends.indices)

    def _read(self, i: Int) -> Self.Element:
        var (first, size) = self.ends.interval(i)
        return _FoldRows[Self.C, Self.make]._range(self.values, first, size)


# A borrowed tensor can have another mutable view. Never rely on the
# original compaction to prove disjoint writes through today's offsets.
@fieldwise_init
struct _InvalidEnds[A: _IndexedView & _ScalarFields, B: _IndexedView & _ScalarFields](_IndexedView, _ScalarFields):
    comptime Element = Bool
    var left: Self.A
    var right: Self.B
    var extent: Int64

    def __len__(self) -> Int:
        return len(self.left)

    def _read(self, i: Int) -> Bool:
        var end = rebind_var[Int32](self.left._read(i))
        var start = rebind_var[Int32](self.left._read(i - 1)) if i else Int32(0)
        return (
            start > end or end != rebind_var[Int32](self.right._read(i))
            or (i + 1 == len(self) and Int64(end) != self.extent)
        )


@fieldwise_init
struct _Segments[T: Copyable & Deinitable](Movable):
    var _values: _Storage[Self.T].Out
    var _ends: Dynamic[.int32, 1]

    def values(ref self) -> ref[self] _Storage[Self.T].Out:
        """Borrow the packed vector or columns with `ref x = packed.values()`."""
        return self._values

    def ends(ref self) -> ref[self] Dynamic[.int32, 1]:
        """Borrow exclusive ends with `ref limits = packed.ends()`. Equal ends retain empty slices."""
        return self._ends

    def _check[E: Copyable & Deinitable](self, other: _Segments[E], size: Int) raises:
        var host = _on_host(self._ends, other._ends)
        if self._ends.size() != other._ends.size() or (not self._ends.size() and size):
            raise Error("segments require matching boundaries")

        def invalid[gpu: Bool]() raises {imm} -> Int:
            var checks = _InvalidEnds(_tile(self._ends), _tile(other._ends), Int64(size))
            return _count[gpu](self._ends.context(), checks, _Pass[Bool]())

        if _execute(host, invalid):
            raise Error("invalid or unequal segment boundaries")

    def _retain[Y: Copyable & Deinitable](self, var values: _Storage[Y].Out) raises -> _Segments[Y]:
        var limits = self._ends.copy()
        self._ends.context().synchronize()
        return _Segments[Y](values^, limits^)

    def map[Y: Copyable & Deinitable, //, f: def(var Self.T) thin -> Y](self) raises -> _Segments[Y]:
        """Apply a projection with `packed.map[widen]()`. Copy the ends on the same context."""
        def render[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises -> _Storage[Y].Out:
            comptime assert V.Element == Self.T
            return rebind_var[_Storage[Y].Out](_dense[gpu](ctx, _map_independent(view.copy(), _stage[f]())))

        return self._retain[Y](_stored[Self.T](self._values, self._ends, render))

    def zip_with[E: Copyable & Deinitable, Y: Copyable & Deinitable, //, f: def(var Self.T, var E) thin -> Y](
        self, other: _Segments[E],
    ) raises -> _Segments[Y]:
        """Combine corresponding values with `packed.zip_with[add](other)`.

        Every boundary must match. Checking this reads a scalar count.
        """
        def left[gpu: Bool, A: _IndexedView & Copyable](ctx: _Context, a: A) raises {imm} -> _Storage[Y].Out:
            def right[device: Bool, B: _IndexedView & Copyable](
                other_ctx: _Context, b: B,
            ) raises {imm} -> _Storage[Y].Out:
                if len(a) != len(b):
                    raise Error("segments require matching boundaries")
                self._check(other, len(a))

                def combine(var x: A.Element, var y: B.Element) -> Y:
                    return f(rebind_var[Self.T](x^), rebind_var[E](y^))

                var paired = _ZipView[A, B, Y, combine](a.copy(), b.copy())
                return rebind_var[_Storage[Y].Out](_dense[gpu](ctx, paired))

            return _stored[E](other._values, other._ends, right)

        return self._retain[Y](_stored[Self.T](self._values, self._ends, left))

    def _scan[R: _Seeded, F: _ReadSeed[R]](
        self, initial: F,
    ) raises -> _Outputs[R]:
        def launch[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, values: V) raises {imm} -> _Outputs[R]:
            _check_scan[gpu](len(values))
            self._check(self, len(values))
            var ends = self._ends.tile()
            var n = Int64(len(values))

            def interval(row: Int) {var ends, var n} -> Tuple[Int, Int]:
                var v = _Tile(ends, Int64(ends.dim[0]()))
                return _Boundaries[type_of(v), True](v^, n).interval(row)

            return _scan_ranges[gpu, R, 1](
                self._ends.context(), values, self._ends.size(),
                _RowOrder(1, n, 1), _vector_layout(Int(n)), initial, interval, _Allocate(),
            )

        return _stored[Self.T](self._values, self._ends, launch)

    def scan[
        S: AnyType, C: Copyable & Deinitable, Y: Copyable & Deinitable,
        //, step: def(var C, var Self.T) thin -> Tuple[C, Y], reverse: Bool = False,
    ](self, seeds: S) raises -> _Outputs[_Recurrence[C, Self.T, Y, step, reverse]]:
        """Use `var (states, values) = packed.scan[step](seeds)` with one seed per segment.

        Emissions use packed positions. Each empty segment returns its seed.
        """
        comptime R = _Recurrence[C, Self.T, Y, step, reverse]

        def start[F: _ReadSeed[R]](initial: F) raises {imm self} -> _Outputs[R]:
            return self._scan[R](initial)

        return _seeded[R](seeds, self._ends, self._ends.size(), start)

    def prefix[P: ParallelMonoid, reverse: Bool = False, exclusive: Bool = False](
        self,
    ) raises -> Tuple[_Storage[Self.T].Out, _Storage[Self.T].Out]:
        """Use `var (totals, values) = packed.prefix[Add]()` for independent ordered prefixes.

        Empty segments contribute the identity. Emissions retain packed positions.
        """
        _check_parallel[P]()
        comptime assert Self.T == P.Algebra.Value, "prefix monoid must match packed values"

        def initial(i: Int) {} -> Self.T:
            return _OrderedTerms[P, Self.T, reverse].empty()

        comptime R = _Recurrence[Self.T, Self.T, Self.T, _prefix_step[P, Self.T, reverse, exclusive], reverse]
        return rebind_var[Tuple[_Storage[Self.T].Out, _Storage[Self.T].Out]](self._scan[R](initial))

    def fold[C: Fold, //, make: def() thin -> C](self) raises -> _FoldStorage[C].Out:
        """Reuse each range in order with `packed.fold[total]()`."""
        comptime assert C.Input == Self.T, "fold input must match the packed values"
        _FoldRows[C, make]._check()
        comptime Out = _FoldStorage[C].Out

        def launch[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises {imm} -> Out:
            comptime if _MetalBelow[gpu, 3]:
                raise _fold_error()
            else:
                var indices = _tile(self._ends)
                var values = rebind_var[downcast[V, _IndexedView & _ScalarFields]](view.copy())
                var bounds = _Boundaries[type_of(indices), True](indices^, Int64(len(values)))
                var slices = _Slices[type_of(indices), type_of(values), C, make](bounds^, values^)
                return rebind_var[Out](_dense[gpu, _FoldStorage[C]](self._ends.context(), slices))

        return _stored[Self.T](self._values, self._ends, launch)


@fieldwise_init
struct _Packed[N: _Node, P: Unary & Copyable, F: Unary & Copyable]:
    var query: _Query[Self.N, Self.P, Self.F]
    var axis: Int
    comptime Out = _Segments[downcast[Self.F.Out, Copyable & Deinitable]]

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Self.Out:
        """Pack matching values in slice order, as in `query.compact(axis=0).run(x)`."""
        from numax.stats.statistics import cumsum
        type_of(self.query)._check_membership()
        comptime rank = Xs[0].rank
        comptime assert not Self.N._flat, "finish axis operations before flattening"

        def pack[gpu: Bool, V: _IndexedView & Copyable](
            ctx: _Context, view: V, dims: _Dims[rank],
        ) raises {imm} -> Self.Out:
            var shape = _shape_of[rank](self.axis, dims)
            _check_size(shape.rows)
            _check_size(len(view))
            if not len(view):
                var none = _gather[gpu](ctx, view, _Matches(0, None), self.query.projection)
                var empty = Self.Out(rebind_var[_Storage[Self.Out.T].Out](none^), empty_dyn[.int32, 1](shape.rows, ctx=ctx))
                ctx.synchronize()
                return empty^
            var ordered = _Reindexed(view.copy(), shape.order(shape.columns))
            var mask = _mask[gpu](ctx, ordered, self.query.predicate)
            var matches = _Matches.from_mask[gpu](mask)
            var values = _gather[gpu](ctx, ordered, matches, self.query.projection)
            var prefix = cumsum[axis=0, gpu=gpu](mask)
            var tails = _Stride(shape.columns - 1, shape.rows, shape.columns)
            var ends = _dense[gpu](ctx, _Reindexed(_tile(prefix), tails^))
            return Self.Out(rebind_var[_Storage[Self.Out.T].Out](values^), rebind_var[Dynamic[.int32, 1]](ends^))

        return _visit[rank](self.query._producer(), pack, *inputs)


@fieldwise_init
struct _Runs[K: _IndexedView & _ScalarFields, I: _IndexedView & _ScalarFields](
    _IndexedView, _ScalarFields,
):
    comptime Element = Tuple[Self.K.Element, Int64]
    var keys: Self.K
    var starts: Self.I

    def __len__(self) -> Int:
        return len(self.starts)

    def interval(self, i: Int) -> Tuple[Int, Int]:
        return _Boundaries[Self.I, False](self.starts.copy(), Int64(len(self.keys))).interval(i)

    def _read(self, i: Int) -> Self.Element:
        var (first, size) = self.interval(i)
        return (self.keys._read(first), Int64(size))


comptime _SegmentResult[d: DType, result: DType] = Tuple[Dynamic[d, 1], Dynamic[result, 1]]


def _runs[X: TensorLike](keys: X) raises -> _SegmentResult[X.dtype, .int64]:
    _vector[False](keys)

    def launch[gpu: Bool]() raises {imm} -> _SegmentResult[X.dtype, .int64]:
        var starts = _starts[gpu](keys.context(), _tile(keys))
        var runs = _Runs(_tile(keys), _tile(starts))
        return rebind_var[_SegmentResult[X.dtype, .int64]](_dense[gpu](keys.context(), runs))

    return _execute(_on_host(keys), launch)


@fieldwise_init
struct _Groups[
    K: _IndexedView & _ScalarFields, I: _IndexedView & _ScalarFields,
    V: _IndexedView & _ScalarFields, C: Fold, make: def() thin -> C,
](_IndexedView, _ScalarFields):
    comptime Element = Tuple[Self.K.Element, Self.C.Out]
    var runs: _Runs[Self.K, Self.I]
    var values: Self.V

    def __len__(self) -> Int:
        return len(self.runs)

    def _read(self, i: Int) -> Self.Element:
        var (first, size) = self.runs.interval(i)
        var value = _FoldRows[Self.C, Self.make]._range(self.values, first, size)
        return (self.runs.keys._read(first), value^)


def _stable_order[K: TensorLike, //, gpu: Bool](keys: K) raises -> Dynamic[.int64, 1]:
    comptime if gpu:
        # NuMax's device sort compares (value, position) pairs.
        return argsort[gpu=True](keys)
    else:
        # The pinned CPU argsort can reorder equal integer keys across
        # blocks. Make position the explicit tie-breaker in std.sort.
        from fp.iteration import collect_list, map
        from std.builtin.sort import sort
        from numax.core.tensor import asarray
        var order = collect_list(map(range(keys.size()), _ordinal))
        var tile = keys.tile()

        def before(i: Int64, j: Int64) {imm tile} -> Bool:
            var x = tile[Int(i)]
            var y = tile[Int(j)]
            # NaNs compare unequal at a run boundary. Put them last
            # just as NuMax does so they cannot split a numeric group.
            comptime if K.dtype.is_floating_point():
                if x != x or y != y:
                    return x == x or (y != y and i < j)
            return x < y or (x == y and i < j)

        sort(order, before)
        return asarray(Span(order), keys.context())


comptime _GroupStorage[d: DType, C: Fold] = _Product[_Column[Scalar[d]], _FoldStorage[C]]


def _group[
    C: Fold, K: TensorLike, //, make: def() thin -> C,
](keys: K, items: _Storage[C.Input].Out) raises -> _GroupStorage[K.dtype, C].Out:
    _FoldRows[C, make]._check()
    _vector(keys)
    _check_size(keys.size())
    comptime Out = _GroupStorage[K.dtype, C].Out

    def launch[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises {imm} -> Out:
        if len(view) != keys.size():
            raise Error("each value requires exactly one key")
        var values = rebind_var[downcast[V, _IndexedView & _ScalarFields]](view.copy())
        comptime if _MetalBelow[gpu, 3]:
            raise _fold_error()
        else:
            # Stable sorting preserves the original order within each run.
            # Sort only first positions to restore first-seen key order.
            var order = _stable_order[gpu](keys)
            var sorted_keys = _Reindexed(_tile(keys), _tile(order))
            var starts = _starts[gpu](keys.context(), sorted_keys.copy())
            var heads = _Reindexed(_tile(order), _tile(starts))
            var first = rebind_var[Dynamic[.int64, 1]](_dense[gpu](keys.context(), heads))
            var seen = argsort[gpu=gpu](first)
            var runs = _Runs(sorted_keys^, _tile(starts))
            var input = _Reindexed(values.copy(), _tile(order))
            var groups = _Groups[type_of(runs.keys), type_of(runs.starts), type_of(input), C, make](runs^, input^)
            var result = _Reindexed(groups^, _tile(seen))
            return rebind_var[Out](_dense[gpu, _GroupStorage[K.dtype, C]](keys.context(), result))

    return _stored[C.Input](items, keys, launch)


@fieldwise_init
struct _RunLengths[N: _Node](_Terminal):
    comptime _Answer[C: _Natural] = _SegmentResult[C.Result[Self.N], .int64]
    var plan: Plan[Self.N]

    def run[*Xs: TensorLike, O: Movable & Deinitable = _SegmentResult[_Inputs[*Xs].Result[Self.N], .int64]](self, *inputs: *Xs) raises -> O:
        """Return the first value and Int64 length of each consecutive run."""
        comptime d = _Inputs[*Xs].Result[Self.N]
        comptime if Self.N == _Input[0] and Xs.length == 1:
            return rebind_var[O](_runs(inputs[0]))
        else:
            var values = rebind_var[Dynamic[d, 1]](_natural(self.plan, *inputs))
            return rebind_var[O](_runs(values))


@fieldwise_init
struct _Grouping[N: _Node, F: Unary & Copyable, C: Fold, make: def() thin -> C](_Terminal):
    var plan: Plan[Self.N]
    var key: Self.F

    comptime _Answer[T: _Natural] = _GroupStorage[_ScalarDType[Self.F.Out], Self.C].Out

    def run[
        *Xs: TensorLike, O: Movable & Deinitable = _GroupStorage[_ScalarDType[Self.F.Out], Self.C].Out,
    ](self, *inputs: *Xs) raises -> O:
        """Return keys in first-seen order and the results of their independent folds."""
        comptime K = Dynamic[_ScalarDType[Self.F.Out], 1]
        comptime V = _Storage[Self.F.Arg].Out
        var both = Plan(self.plan._producer().copy()).fork(self.key.copy(), _Pass[Self.F.Arg]())
        var (keys, values) = rebind_var[Tuple[K, V]](_natural(both, *inputs))
        comptime assert Self.C.Input == Self.F.Arg, "group input must match the values"
        return rebind_var[O](_group[Self.make](keys, rebind[_Storage[Self.C.Input].Out](values)))


def _ordinal(var i: Int) -> Int64:
    return Int64(i)


@fieldwise_init
struct _Expansion[
    N: _Node, A: Movable & Deinitable, Y: Movable & Deinitable,
    size: def(var A) thin -> Int32, emit: def(var A, var Int) thin -> Y,
](_Terminal):
    var node: Self.N
    comptime Storage = _Storage[Self.Y]
    comptime Out = Self.Storage.Out
    comptime _Answer[C: _Natural] = Self.Out

    @staticmethod
    def _size(var x: Self.A) -> Int64:
        # At most Int32.max inputs, each contributing at most 2**31.
        # Thus the entire Int64 prefix fits, even for invalid lengths.
        var n = Self.size(x^)
        return Int64(n) if n >= 0 else Int64(Int32.max) + 1

    def run[*Xs: TensorLike, O: Movable & Deinitable = Self.Out](self, *inputs: *Xs) raises -> O:
        """Expand a vector in input order, with local positions starting at zero."""
        from numax.stats.statistics import cumsum
        from numax.core import searchsorted
        from ._read import _each_read
        from ._binding import _run

        def expand[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises -> Self.Out:
            comptime assert Self.A == V.Element
            _check_size(len(view))
            def empty[D: _Buffer](var output: D) raises:
                pass

            if not len(view):
                return rebind_var[Self.Out](Self.Storage.allocate(ctx, _vector_layout(0), empty))
            var sizes = _map_independent(view.copy(), _stage[Self._size]())
            var counts = rebind_var[Dynamic[.int64, 1]](_dense[gpu](ctx, sizes))
            var ends = cumsum[axis=0, gpu=gpu](counts)
            var total = ends[len(view) - 1]
            if total < 0 or total > Int64(Int32.max):
                raise Error("negative expansion size or output larger than Int32.max")
            var n = Int(total)
            if not n:
                return rebind_var[Self.Out](Self.Storage.allocate(ctx, _vector_layout(0), empty))
            # A right insertion point skips every zero-size segment.
            var positions = _map_independent(_Stride(0, n, 1), _stage[_ordinal]())
            var queries = rebind_var[Dynamic[.int64, 1]](_dense[gpu](ctx, positions))
            var owners = searchsorted[right=True, gpu=gpu](ends, queries)
            var which = owners.tile()
            var bounds = ends.tile()

            def fill[D: _Buffer](var dst: D) raises {imm}:
                def write[T: _IndexedView](i: Int, src: T) {var which, var bounds, var dst}:
                    var j = Int(which[i])
                    var start = Int(bounds[j - 1]) if j else 0
                    dst.put(i, rebind_var[D.Value](Self.emit(rebind_var[Self.A](src._read(j)), i - start)))

                _each_read[gpu](ctx, n, view, write)
                ctx.synchronize()

            return rebind_var[Self.Out](Self.Storage.allocate(ctx, _vector_layout(n), fill))

        return rebind_var[O](_run[False](self.node, expand, *inputs))
