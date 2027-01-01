"""Apply the plan's sequential transition independently across rows."""

from fp.arrays._terminals import _Seeded, _position, _width
from fp._internal.loops import _indexed
from fp.iteration._properties import _NativeScalar, _ScalarDType
from numax.core import TensorLike
from numax.core.tensor import Dynamic, empty_dyn
from std.builtin.rebind import rebind_var
from fp.iteration._sources import _IndexedView
from fp.arrays._plan import _Node
from max.gpu.host import DeviceContext
from ._binding import _run
from ._read import _each_read
from ._placement import _MetalBelow, _on_host, _vector


comptime _Outputs[R: _Seeded] = Tuple[
    Dynamic[_ScalarDType[R.Carry], 1], Dynamic[_ScalarDType[R.Emission], 1]
]


def _scan[N: _Node, R: _Seeded, S: TensorLike, *Xs: TensorLike](
    node: N, request: R, seeds: S, *inputs: *Xs,
) raises -> _Outputs[R]:
    comptime assert R.Carry == Scalar[S.dtype], "seed dtype must match the carry"
    comptime assert _NativeScalar[R.Emission], "tensor scan must emit a native scalar"
    comptime out_type = _ScalarDType[R.Emission]
    _ = _on_host(seeds, inputs[0])
    _vector(seeds)
    var rows = request._rows()

    def consume[gpu: Bool, V: _IndexedView & Copyable](
        ctx: DeviceContext.Unknown, view: V,
    ) raises {imm seeds, var rows} -> _Outputs[R]:
        comptime assert R.Input == V.Element, "input dtype must match the transition"
        var width = _width(len(view), rows)
        if seeds.size() != rows:
            raise Error("scan requires one seed per sequence")
        # With Mojo 1.3 on Metal the transition can be skipped at O0–O2,
        # returning unchanged seeds and leaving the emissions unwritten.
        comptime if _MetalBelow[gpu, 3]:
            if width:
                raise Error("nonempty tensor scan on Metal requires -O3")
        var final = empty_dyn[S.dtype, 1](rows, ctx=ctx)
        var output = empty_dyn[out_type, 1](len(view), ctx=ctx)
        var initial = seeds.tile()
        var dst = output.tile()
        var sums = final.tile()
        var extent = Int64(width)

        def scan_row[A: _IndexedView](row: Int, src: A) {var}:
            # The row loop borrows the prepared source throughout the scan.
            var source = Pointer(to=src)
            comptime State = Tuple[type_of(source), type_of(dst), Int, Int]

            def advance(var carry: Scalar[S.dtype], i: Int, state: State) -> Scalar[S.dtype]:
                var j = state[2] + _position[R.Reverse](i, state[3])
                var item = state[0][]._read(j)
                var (next, value) = R._advance(rebind_var[R.Carry](carry), rebind_var[R.Input](item^))
                state[1][j] = rebind_var[Scalar[out_type]](value^)
                return rebind_var[Scalar[S.dtype]](next^)

            var n = Int(extent)
            sums[row] = _indexed[Scalar[S.dtype], State, Never, advance, 1](
                0, n, (source, dst, row * n, n), initial[row]
            )

        _each_read[gpu](ctx, rows, view, scan_row)
        ctx.synchronize()
        return (rebind_var[Dynamic[_ScalarDType[R.Carry], 1]](final^), output^)

    return _run(node, consume, *inputs)
