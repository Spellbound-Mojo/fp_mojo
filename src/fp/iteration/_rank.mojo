"""Count independent predicate matches at a caller-selected width."""

from std.algorithm import vectorize
from std.builtin.rebind import rebind_var
from ._accumulation import _CountAccepted
from ._exact_addition import _contribution
from ._packs import _load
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

    def count[width: Int](i: Int) {imm view, imm rule, mut lanes, mut total}:
        var x = _load[width, V, R.Input](view, i)
        var mask = rule.matches(x)
        comptime if width == 1:
            total = _CountAccepted.combine(total, Bool(mask))
        else:
            comptime assert width == w
            lanes += rebind_var[type_of(lanes)](_contribution[True](rule, x, mask))

    vectorize[w](len(view), count)
    return total + Int(lanes.reduce_add())
