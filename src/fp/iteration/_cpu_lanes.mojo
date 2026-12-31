"""Fixed-shape CPU output for independently mapped positions."""

from std.algorithm import vectorize
from ._sources import _IndexedView
from ._packs import _can_pack, _load
from ._lanes import _LaneOp


def _write_map[w: SIMDLength, V: _IndexedView, F: _LaneOp, o: MutOrigin](
    view: V, op: F, output: Span[Scalar[F.Output], o],
) raises:
    """Share the pack writer and scalar tail with dense materialization."""
    comptime assert F.Total and V.Element == Scalar[F.Input]
    var n = len(view)
    if n > len(output):
        raise Error("pointwise output needs space for every input")

    def write[width: Int](i: Int) {imm view, imm op, imm output}:
        # vectorize emits only complete packs and scalar remainder calls.
        # Both shapes fit the checked prefix.
        output.unsafe_ptr().unsafe_store(i, op(_load[width, V, F.Input](view, i)))

    comptime if w > 1:
        if _can_pack(view):
            vectorize[w](n, write)
            return
    vectorize[1](n, write)
