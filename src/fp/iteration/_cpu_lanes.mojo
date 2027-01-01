"""Shared pack traversal for dense outputs, forks and selection."""

from std.algorithm import vectorize
from ._sources import _IndexedView
from ._packs import _can_pack, _load
from ._lanes import _LaneOp


@inline(.always)
def _each_pack[
    w: SIMDLength, d: DType, V: _IndexedView, F: def[width: Int](Int, SIMD[d, width]),
](view: V, visit: F):
    """Load each full pack or scalar tail once for all its destinations."""
    comptime assert V.Element == Scalar[d]

    def read[width: Int](i: Int) {imm view, imm visit}:
        visit[width](i, _load[width, V, d](view, i))

    comptime if w > 1:
        if _can_pack(view):
            vectorize[w](len(view), read)
            return
    vectorize[1](len(view), read)


def _write_map[w: SIMDLength, V: _IndexedView, F: _LaneOp, o: MutOrigin](
    view: V, op: F, output: Span[Scalar[F.Output], o],
) raises:
    """Share the pack writer and scalar tail with dense materialization."""
    comptime assert F.Total and V.Element == Scalar[F.Input]
    var n = len(view)
    if n > len(output):
        raise Error("pointwise output needs space for every input")

    def write[width: Int](i: Int, x: SIMD[F.Input, width]) {imm op, imm output}:
        output.unsafe_ptr().unsafe_store(i, op(x))

    _each_pack[w, F.Input](view, write)
