"""Apply the plan's sequential transition independently across rows."""

from fp.arrays._terminals import _Seeded, _require_slots
from fp.arrays.terminals import _scan_row
from fp.callables._scan import _Carry
from numax.core import TensorLike
from std.builtin.device_passable import DevicePassable
from std.builtin.rebind import rebind_var, downcast
from fp.iteration._sources import _IndexedView
from fp.iteration._views import _Reindexed
from fp.arrays._plan import _Node
from ._binding import _run, _extents
from ._read import _each_read
from ._matrix import _Dims, _dimensions, _row_layout, _RowShape, _RowLayout, _RowOrder
from ._results import _Decode, _Buffer, _Storage, _allocate_pair, _vector_layout
from ._placement import _Context, _MetalBelow, _on_host, _vector


comptime _Outputs[R: _Seeded, rank: Int = 1] = Tuple[
    _Storage[R.Carry].Out, _Storage[R.Emission].Output[_RowLayout[rank]]
]


comptime _WritePair = def[A: _Buffer, B: _Buffer](var A, var B) raises


# Storage is resolved outside the transition. Caller buffers and freshly
# allocated tensors share one traversal and one completion point.
trait _ScanStorage:
    comptime Out[R: _Seeded, rank: Int]: Movable & Deinitable

    def supply[R: _Seeded, rank: Int, K: _WritePair](
        self, ctx: _Context, rows: Int, size: Int, layout: _RowLayout[rank], write: K,
    ) raises -> Self.Out[R, rank]: ...


@fieldwise_init
struct _Allocate(_ScanStorage):
    comptime Out[R: _Seeded, rank: Int] = _Outputs[R, rank]

    def supply[R: _Seeded, rank: Int, K: _WritePair](
        self, ctx: _Context, rows: Int, size: Int, layout: _RowLayout[rank], write: K,
    ) raises -> Self.Out[R, rank]:
        return rebind_var[Self.Out[R, rank]](
            _allocate_pair[_Storage[R.Carry], _Storage[R.Emission]](ctx, _vector_layout(rows), layout, write)
        )


@fieldwise_init
struct _Supplied[A: _Buffer, B: _Buffer](_ScanStorage):
    comptime Out[R: _Seeded, rank: Int] = NoneType
    var states: Self.A
    var emissions: Self.B
    var capacity: Int

    def supply[R: _Seeded, rank: Int, K: _WritePair](
        self, ctx: _Context, rows: Int, size: Int, layout: _RowLayout[rank], write: K,
    ) raises -> Self.Out[R, rank]:
        _require_slots(size, self.capacity)
        write(self.states, self.emissions)
        return None


def _seeds[X: TensorLike, *Ss: TensorLike](x: X, rows: Int, *seeds: *Ss) raises:
    _ = _on_host(x, *seeds)
    comptime for i in range(Ss.length):
        _vector(seeds[i])
        if seeds[i].size() != rows:
            raise Error("scan requires one seed per sequence")


comptime _ReadSeed[R: _Seeded] = (def(Int) -> R.Carry) & DevicePassable & ImplicitlyCopyable & RegisterPassable
comptime _Start[R: _Seeded, O: Movable & Deinitable] = def[F: _ReadSeed[R]](F) raises -> O


# Only Tuple can expose its element types. Borrow its fields here and
# keep their actual origins through the common range traversal.
trait _SeedColumns:
    def _start[R: _Seeded, X: TensorLike, O: Movable & Deinitable, K: _Start[R, O]](
        self, x: X, rows: Int, use: K,
    ) raises -> O: ...


__extension Tuple(_SeedColumns):
    def _start[R: _Seeded, X: TensorLike, O: Movable & Deinitable, K: _Start[R, O]](
        self, x: X, rows: Int, use: K,
    ) raises -> O:
        comptime assert Self.Ts.length == 2 or Self.Ts.length == 3, "expected two or three seed columns"
        comptime A = downcast[Self.Ts[0], TensorLike]
        comptime B = downcast[Self.Ts[1], TensorLike]
        ref a = rebind[A](self[0])
        ref b = rebind[B](self[1])
        comptime D = _Decode[R.Carry]
        comptime if Self.Ts.length == 2:
            comptime assert D.Fields == Tuple[Scalar[A.dtype], Scalar[B.dtype]], "seed dtype must match the carry"
            _seeds(x, rows, a, b)
            var left = a.tile()
            var right = b.tile()

            def read_seed(i: Int) {var left, var right} -> R.Carry:
                return D.read(left[i], right[i])

            return use(read_seed)
        else:
            ref c = rebind[downcast[Self.Ts[2], TensorLike]](self[2])
            _seeds(x, rows, a, b, c)
            var flags = a.tile()
            var values = b.tile()
            var errors = c.tile()

            def read_result(i: Int) {var flags, var values, var errors} -> R.Carry:
                return D.read(flags[i], (values[i], errors[i]))

            return use(read_result)


def _seeded[
    R: _Seeded, S: AnyType, X: TensorLike, O: Movable & Deinitable, K: _Start[R, O],
](seeds: S, x: X, rows: Int, use: K) raises -> O:
    comptime if conforms_to(S, TensorLike):
        comptime A = downcast[S, TensorLike]
        comptime assert R.Carry == Scalar[A.dtype], "seed dtype must match the carry"
        ref a = rebind[A](seeds)
        _seeds(x, rows, a)
        var initial = a.tile()

        def read_seed(i: Int) {var initial} -> R.Carry:
            return rebind_var[R.Carry](initial[i])

        return use(read_seed)
    else:
        return rebind[downcast[S, _SeedColumns]](seeds)._start[R](x, rows, use)


def _scan[matrix: Bool, R: _Seeded, N: _Node, S: AnyType, O: _ScanStorage, *Xs: TensorLike](
    node: N, shape: _RowShape, seeds: S, storage: O, *inputs: *Xs,
) raises -> O.Out[R, Xs[0].rank]:
    def start[F: _ReadSeed[R]](initial: F) raises {imm} -> O.Out[R, Xs[0].rank]:
        return _scan_with[matrix, R](node, shape, initial, storage, *inputs)

    return _seeded[R](seeds, inputs[0], shape.rows, start)


def _check_scan[gpu: Bool](n: Int) raises:
    # Mojo 1.3 on Metal can return unchanged seeds and unwritten emissions.
    comptime if _MetalBelow[gpu, 3]:
        if n:
            raise Error("nonempty tensor scan on Metal requires -O3")


def _scan_with[matrix: Bool, R: _Seeded, N: _Node, F: _ReadSeed[R], O: _ScanStorage, *Xs: TensorLike](
    node: N, shape: _RowShape, read_seed: F, storage: O, *inputs: *Xs,
) raises -> O.Out[R, Xs[0].rank]:
    var dims = _dimensions(inputs[0])

    def consume[gpu: Bool, V: _IndexedView & Copyable](
        ctx: _Context, view: V,
    ) raises {imm read_seed, imm shape, imm dims, imm storage} -> O.Out[R, Xs[0].rank]:
        var logical = dims
        comptime if N._changed:
            logical = _extents[Xs[0].rank](view)
        return _uniform[gpu, R, Xs[0].rank](ctx, view, shape, logical, read_seed, storage)

    return _run[matrix, gather=matrix](node, consume, *inputs)


def _uniform[
    gpu: Bool, R: _Seeded, rank: Int, V: _IndexedView & Copyable, F: _ReadSeed[R], O: _ScanStorage,
](
    ctx: _Context, view: V, shape: _RowShape, dims: _Dims[rank], read_seed: F, storage: O,
) raises -> O.Out[R, rank]:
    var width = shape.width(len(view))
    _check_scan[gpu](len(view))
    var extent = Int64(width)

    def interval(row: Int) {var extent} -> Tuple[Int, Int]:
        return (row * Int(extent), Int(extent))

    return _scan_ranges[gpu, R, rank](
        ctx, view, shape.rows, shape.order(width), _row_layout[rank](dims, len(view)),
        read_seed, interval, storage,
    )


# The same transition visits a fixed row or a checked packed interval.
# Only the position map knows where an emission belongs in the output.
def _scan_ranges[
    gpu: Bool, R: _Seeded, rank: Int, V: _IndexedView & Copyable, O: _ScanStorage,
    F: _ReadSeed[R],
    I: (def(Int) -> Tuple[Int, Int]) & DevicePassable & ImplicitlyCopyable & RegisterPassable,
](
    ctx: _Context, view: V, rows: Int, order: _RowOrder, layout: _RowLayout[rank],
    read_seed: F, interval: I, storage: O,
) raises -> O.Out[R, rank]:
    comptime assert R.Input == V.Element, "input dtype must match the transition"
    def output[C: _Buffer, D: _Buffer](var sums: C, var dst: D) raises {imm}:
        comptime assert C.Value == R.Carry and D.Value == R.Emission, "destinations must match scan state and emission"

        def emit(target: Tuple[D, _RowOrder], i: Int, var value: R.Emission):
            target[0].put(target[1]._read(i), rebind_var[D.Value](value^))

        def scan_row[A: _IndexedView](row: Int, src: A) {var}:
            var (first, width) = interval(row)
            var carry = _Carry(read_seed(row))
            _scan_row[R.Reverse, R.Input, R.Emission, R._advance, emit](
                src, first, width, carry, (dst, order)
            )
            sums.put(row, rebind_var[C.Value](carry.take()))

        if order.inner != 1:
            var column = _Reindexed(view.copy(), order)
            _each_read[gpu](ctx, rows, column, scan_row)
        else:
            _each_read[gpu](ctx, rows, view, scan_row)
        ctx.synchronize()

    return storage.supply[R, rank](ctx, rows, len(view), layout, output)
