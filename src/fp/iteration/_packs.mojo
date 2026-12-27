"""Storage and target capabilities for independent lane operations."""

from std.sys import simd_width_of
from std.sys.info import is_gpu
from ._sources import _ContiguousView, _IndexedView


comptime _MaxPackWidth = 16


def _pack_width[V: _IndexedView, dtype: DType]() -> Int:
    """Only complete, directly readable packs can use native vector loads."""
    comptime if is_gpu() or not conforms_to(V, _ContiguousView):
        return 1
    else:
        comptime assert V.Element == Scalar[dtype]
        return max(1, min(_MaxPackWidth, simd_width_of[dtype]()))
