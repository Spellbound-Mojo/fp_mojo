"""Count independent predicate matches at a caller-selected width."""

from std.builtin.rebind import rebind_var
from ._accumulation import _CountAccepted
from ._cpu_lanes import _each_pack
from ._selection import _SelectionRule
from ._sources import _IndexedView


@inline(.always)
def _count_matches[w: SIMDLength, V: _IndexedView, R: _SelectionRule](
    view: V, rule: R
) -> Int:
    """Count unit contributions without evaluating the projection."""
    comptime assert V.Element == Scalar[R.Input]
    # Unit contributions cannot exceed the input length. Keep independent
    # lane counts until one final reduction. The tail never observes padding.
    var lanes = SIMD[DType.int64, w]()
    var total = _CountAccepted.start()

    def count[width: Int](i: Int, x: SIMD[R.Input, width]) {imm rule, mut lanes, mut total}:
        var mask = rule.matches(x)
        comptime if width == 1:
            total = _CountAccepted.combine(total, Bool(mask))
        else:
            comptime assert width == w
            lanes += rebind_var[type_of(lanes)](mask.cast[DType.int64]())

    _each_pack[w, R.Input](view, count)
    return total + Int(lanes.reduce_add())
