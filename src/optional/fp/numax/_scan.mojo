"""Apply the plan's sequential transition independently across rows."""

from fp.arrays._terminals import _Seeded
from fp.arrays.terminals import _scan_row
from fp.callables._scan import _Carry
from fp.iteration._properties import _NativeScalar, _ScalarDType
from numax.core import TensorLike
from numax.core.tensor import Dynamic
from std.builtin.rebind import rebind_var
from fp.iteration._sources import _IndexedView
from fp.iteration._views import _Reindexed
from fp.arrays._plan import _Node
from ._binding import _run
from ._read import _each_read
from ._matrix import _row_layout, _RowShape, _RowValues, _RowOrder
from ._results import _Buffer, _Column, _allocate_pair, _vector_layout
from ._placement import _Context, _MetalBelow, _on_host, _vector


comptime _Outputs[R: _Seeded, matrix: Bool = False] = Tuple[
    Dynamic[_ScalarDType[R.Carry], 1], _RowValues[_ScalarDType[R.Emission], matrix]
]


def _scan[matrix: Bool, R: _Seeded, N: _Node, S: TensorLike, *Xs: TensorLike](
    node: N, shape: _RowShape, seeds: S, *inputs: *Xs,
) raises -> _Outputs[R, matrix]:
    comptime assert R.Carry == Scalar[S.dtype], "seed dtype must match the carry"
    comptime assert _NativeScalar[R.Emission], "tensor scan must emit a native scalar"
    _ = _on_host(seeds, inputs[0])
    _vector(seeds)

    def consume[gpu: Bool, V: _IndexedView & Copyable](
        ctx: _Context, view: V,
    ) raises {imm seeds, imm shape} -> _Outputs[R, matrix]:
        comptime assert R.Input == V.Element, "input dtype must match the transition"
        var rows = shape.rows
        var width = shape.width(len(view))
        if seeds.size() != rows:
            raise Error("scan requires one seed per sequence")
        # With Mojo 1.3 on Metal the transition can be skipped at O0–O2,
        # returning unchanged seeds and leaving the emissions unwritten.
        comptime if _MetalBelow[gpu, 3]:
            if rows and width:
                raise Error("nonempty tensor scan on Metal requires -O3")
        var initial = seeds.tile()
        var extent = Int64(width)
        var order = shape.order(width)

        def output[C: _Buffer, D: _Buffer](var sums: C, var dst: D) raises {imm}:
            comptime assert C.Value == R.Carry and D.Value == R.Emission

            def emit(target: Tuple[D, _RowOrder], i: Int, var value: R.Emission):
                target[0].put(target[1]._read(i), rebind_var[D.Value](value^))

            def scan_row[A: _IndexedView](row: Int, src: A) {var}:
                var carry = _Carry(rebind_var[R.Carry](initial[row]))
                _scan_row[R.Reverse, R.Input, R.Emission, R._advance, emit](
                    src, row, Int(extent), carry, (dst, order)
                )
                sums.put(row, rebind_var[C.Value](carry.take()))

            if order.by_column:
                var column = _Reindexed(view.copy(), order)
                _each_read[gpu](ctx, rows, column, scan_row)
            else:
                _each_read[gpu](ctx, rows, view, scan_row)
            ctx.synchronize()

        return rebind_var[_Outputs[R, matrix]](
            _allocate_pair[_Column[R.Carry], _Column[R.Emission]](
                ctx, _vector_layout(rows), _row_layout[matrix](shape, width), output
            )
        )

    return _run[matrix](node, consume, *inputs)
