"""Fixed-shape CPU output for independently mapped positions."""

from ._sources import _IndexedView
from ._packs import _can_pack, _load, _load_one
from ._lanes import _LaneOp


def _write_map[w: SIMDLength, V: _IndexedView, F: _LaneOp, o: MutOrigin](
    view: V, op: F, output: Span[Scalar[F.Output], o],
) raises:
    """Share the pack writer and scalar tail with dense materialization."""
    comptime assert F.Total and V.Element == Scalar[F.Input]
    var n = len(view)
    if n > len(output):
        raise Error("pointwise output needs space for every input")
    var first = 0
    comptime if w > 1:
        first = n - n % w if _can_pack(view) else 0
        for i in range(0, first, w):
            var x = _load[w, V, F.Input](view, i)
            var pack = op(x)
            # SAFETY: each complete pack fits the checked prefix.
            output.unsafe_ptr().unsafe_store(i, pack)
    for i in range(first, n):
        output[i] = op(_load_one[V, F.Input](view, i))
