"""Storage and target capabilities for independent lane operations."""

from std.builtin.rebind import downcast, rebind_var
from std.sys import simd_width_of
from std.sys.info import is_gpu
from ._sources import _PackView, _IndexedView


comptime _MaxPackWidth = 16


def _pack_width[V: _IndexedView, dtype: DType]() -> Int:
    """Only complete, directly readable packs can use native vector loads."""
    comptime if is_gpu() or not conforms_to(V, _PackView):
        return 1
    else:
        comptime assert V.Element == Scalar[dtype]
        return max(1, min(_MaxPackWidth, simd_width_of[dtype]()))


@inline(.always)
def _can_pack[V: _IndexedView](view: V) -> Bool:
    comptime if conforms_to(V, _PackView):
        return rebind[downcast[V, _PackView]](view)._can_pack()
    else:
        return False


@inline(.always)
def _load_one[V: _IndexedView, dtype: DType](view: V, first: Int) -> Scalar[dtype]:
    # Each query constructor verifies the view produces this exact type.
    return rebind_var[Scalar[dtype]](view._read(first))


@inline(.always)
def _load[w: SIMDLength, V: _IndexedView, dtype: DType](
    view: V, first: Int
) -> SIMD[dtype, w]:
    comptime if w > 1 and conforms_to(V, _PackView):
        return rebind[downcast[V, _PackView]](view)._read_pack[w, dtype](first)
    else:
        comptime assert w == 1
        return _load_one[V, dtype](view, first)
