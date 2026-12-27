"""Fixed-shape CPU output for independently mapped positions."""

from ._sources import _IndexedView
from ._packs import _load
from ._lanes import _LaneOp
from ._lane_views import _LaneMap


def _write_lanes[w: SIMDLength, V: _IndexedView, F: _LaneOp](
    view: _LaneMap[V, F], mut output: List[Scalar[F.Output]],
) raises where F.Total and V.Element == Scalar[F.Input]:
    """Write a total map to a disjoint output, leaving the suffix untouched."""
    var n = len(view)
    if n > len(output):
        raise Error("pointwise output needs space for every input")
    var first = 0
    comptime if w > 1:
        first = n - n % w
        for i in range(0, first, w):
            var x = _load[w, V, F.Input](view.source, i)
            var pack = view.operands.op(x)
            # SAFETY: each complete pack fits the checked prefix.
            output.unsafe_ptr().unsafe_store(i, pack)
    for i in range(first, n):
        output[i] = view._read(i)
