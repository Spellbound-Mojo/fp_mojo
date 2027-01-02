"""Apply the plan's sequential transition independently across rows."""

from fp.arrays._terminals import _Seeded
from fp.arrays.terminals import _scan_row
from fp.callables._scan import _Carry
from numax.core import TensorLike
from std.builtin.device_passable import DevicePassable
from std.builtin.rebind import rebind_var
from fp.iteration._sources import _IndexedView
from fp.iteration._views import _Reindexed
from fp.arrays._plan import _Node
from ._binding import _run, _extents
from ._read import _each_read
from ._matrix import _dimensions, _row_layout, _RowShape, _RowLayout, _RowOrder
from ._results import _Decode, _Buffer, _Storage, _allocate_pair, _vector_layout
from ._placement import _Context, _MetalBelow, _on_host, _vector


comptime _Outputs[R: _Seeded, rank: Int = 1] = Tuple[
    _Storage[R.Carry].Out, _Storage[R.Emission].Output[_RowLayout[rank]]
]


def _seeds[X: TensorLike, *Ss: TensorLike](x: X, rows: Int, *seeds: *Ss) raises:
    _ = _on_host(x, *seeds)
    comptime for i in range(Ss.length):
        _vector(seeds[i])
        if seeds[i].size() != rows:
            raise Error("scan requires one seed per sequence")


def _scan[matrix: Bool, R: _Seeded, N: _Node, S: TensorLike, *Xs: TensorLike](
    node: N, shape: _RowShape, seeds: S, *inputs: *Xs,
) raises -> _Outputs[R, Xs[0].rank]:
    comptime assert R.Carry == Scalar[S.dtype], "seed dtype must match the carry"
    _seeds(inputs[0], shape.rows, seeds)
    var initial = seeds.tile()

    def read_seed(i: Int) {var initial} -> R.Carry:
        return rebind_var[R.Carry](initial[i])

    return _scan_with[matrix, R](node, shape, read_seed, *inputs)


# Mojo allows one variadic pack. Keep the seed arity in these adapters
# and the data inputs in the pack. Both use the ordinary column reader.
def _scan[matrix: Bool, R: _Seeded, N: _Node, A: TensorLike, B: TensorLike, *Xs: TensorLike](
    node: N, shape: _RowShape, seeds: Tuple[A, B], *inputs: *Xs,
) raises -> _Outputs[R, Xs[0].rank]:
    comptime D = _Decode[R.Carry]
    comptime assert D.Fields == Tuple[Scalar[A.dtype], Scalar[B.dtype]], "seed dtype must match the carry"
    _seeds(inputs[0], shape.rows, seeds[0], seeds[1])
    var left = seeds[0].tile()
    var right = seeds[1].tile()

    def read_seed(i: Int) {var left, var right} -> R.Carry:
        return D.read(left[i], right[i])

    return _scan_with[matrix, R](node, shape, read_seed, *inputs)


def _scan[matrix: Bool, R: _Seeded, N: _Node, A: TensorLike, B: TensorLike, C: TensorLike, *Xs: TensorLike](
    node: N, shape: _RowShape, seeds: Tuple[A, B, C], *inputs: *Xs,
) raises -> _Outputs[R, Xs[0].rank]:
    _seeds(inputs[0], shape.rows, seeds[0], seeds[1], seeds[2])
    var flags = seeds[0].tile()
    var values = seeds[1].tile()
    var errors = seeds[2].tile()

    def read_seed(i: Int) {var flags, var values, var errors} -> R.Carry:
        return _Decode[R.Carry].read(flags[i], (values[i], errors[i]))

    return _scan_with[matrix, R](node, shape, read_seed, *inputs)


def _check_scan[gpu: Bool](n: Int) raises:
    # Mojo 1.3 on Metal can return unchanged seeds and unwritten emissions.
    comptime if _MetalBelow[gpu, 3]:
        if n:
            raise Error("nonempty tensor scan on Metal requires -O3")


def _scan_with[matrix: Bool, R: _Seeded, N: _Node, F: (def(Int) -> R.Carry) & DevicePassable & ImplicitlyCopyable & RegisterPassable, *Xs: TensorLike](
    node: N, shape: _RowShape, read_seed: F, *inputs: *Xs,
) raises -> _Outputs[R, Xs[0].rank]:
    var dims = _dimensions(inputs[0])

    def consume[gpu: Bool, V: _IndexedView & Copyable](
        ctx: _Context, view: V,
    ) raises {imm read_seed, imm shape, imm dims} -> _Outputs[R, Xs[0].rank]:
        var width = shape.width(len(view))
        _check_scan[gpu](len(view))
        var extent = Int64(width)

        def interval(row: Int) {var extent} -> Tuple[Int, Int]:
            return (row * Int(extent), Int(extent))

        var logical = dims
        comptime if N._changed:
            logical = _extents[Xs[0].rank](view)
        return _scan_ranges[gpu, R, Xs[0].rank](
            ctx, view, shape.rows, shape.order(width), _row_layout[Xs[0].rank](logical, len(view)),
            read_seed, interval,
        )

    return _run[matrix, gather=matrix](node, consume, *inputs)


# The same transition visits a fixed row or a checked packed interval.
# Only the position map knows where an emission belongs in the output.
def _scan_ranges[
    gpu: Bool, R: _Seeded, rank: Int, V: _IndexedView & Copyable,
    F: (def(Int) -> R.Carry) & DevicePassable & ImplicitlyCopyable & RegisterPassable,
    I: (def(Int) -> Tuple[Int, Int]) & DevicePassable & ImplicitlyCopyable & RegisterPassable,
](
    ctx: _Context, view: V, rows: Int, order: _RowOrder, layout: _RowLayout[rank],
    read_seed: F, interval: I,
) raises -> _Outputs[R, rank]:
    comptime assert R.Input == V.Element, "input dtype must match the transition"
    def output[C: _Buffer, D: _Buffer](var sums: C, var dst: D) raises {imm}:
        comptime assert C.Value == R.Carry and D.Value == R.Emission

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

    return rebind_var[_Outputs[R, rank]](
        _allocate_pair[_Storage[R.Carry], _Storage[R.Emission]](
            ctx, _vector_layout(rows), layout, output
        )
    )
