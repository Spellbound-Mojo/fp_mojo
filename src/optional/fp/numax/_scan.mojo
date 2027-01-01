"""Apply the plan's sequential transition independently across rows."""

from fp.arrays._terminals import _Seeded, _position, _width
from fp._internal.loops import _indexed
from fp.iteration._properties import _NativeScalar, _ScalarDType
from numax.core import TensorLike
from numax.core.tensor import Dynamic, empty_dyn
from std.builtin.rebind import rebind_var
from std.utils.coord import Coord
from ._placement import _MetalBelow, _each, _execute, _on_host, _vector


comptime _Outputs[R: _Seeded] = Tuple[
    Dynamic[_ScalarDType[R.Carry], 1], Dynamic[_ScalarDType[R.Emission], 1]
]


def _scan[R: _Seeded, S: TensorLike, X: TensorLike](
    request: R, seeds: S, x: X,
) raises -> _Outputs[R]:
    comptime assert R.Carry == Scalar[S.dtype], "seed dtype must match the carry"
    comptime assert R.Input == Scalar[X.dtype], "input dtype must match the transition"
    comptime assert _NativeScalar[R.Emission], "tensor scan must emit a native scalar"
    comptime out_type = _ScalarDType[R.Emission]
    var host = _on_host(x, seeds)
    _vector(x)
    _vector(seeds)
    var rows = request._rows()
    var width = _width(x.size(), rows)
    if seeds.size() != rows:
        raise Error("scan requires one seed per sequence")

    def launch[gpu: Bool]() raises {imm x, imm seeds, var rows, var width} -> _Outputs[R]:
        # With Mojo 1.3 on Metal the transition can be skipped at O0–O2,
        # returning unchanged seeds and leaving the emissions unwritten.
        comptime if _MetalBelow[gpu, 3]:
            if width:
                raise Error("nonempty tensor scan on Metal requires -O3")
        var ctx = x.context()
        var final = empty_dyn[S.dtype, 1](rows, ctx=ctx)
        var output = empty_dyn[out_type, 1](x.size(), ctx=ctx)
        var src = x.tile()
        var initial = seeds.tile()
        var dst = output.tile()
        var sums = final.tile()
        comptime State = Tuple[type_of(src), type_of(dst), Int, Int]

        def advance(var carry: Scalar[S.dtype], i: Int, state: State) -> Scalar[S.dtype]:
            var j = state[2] + _position[R.Reverse](i, state[3])
            var (next, value) = R._advance(rebind_var[R.Carry](carry), rebind_var[R.Input](state[0][j]))
            state[1][j] = rebind_var[Scalar[out_type]](value^)
            return rebind_var[Scalar[S.dtype]](next^)

        def scan_row[w: Int, alignment: Int = 1](pos: Coord) {var}:
            var row = Int(pos[0])
            sums[row] = _indexed[Scalar[S.dtype], State, Never, advance, 1](
                0, width, (src, dst, row * width, width), initial[row]
            )

        _each[gpu](ctx, rows, scan_row)
        ctx.synchronize()
        return (rebind_var[Dynamic[_ScalarDType[R.Carry], 1]](final^), output^)

    return _execute(host, launch)
