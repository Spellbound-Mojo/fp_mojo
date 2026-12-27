"""Count independent predicate matches at a caller-selected width."""

from ._accumulation import _CountAccepted
from ._exact_addition import _contribution
from ._packs import _load, _load_one
from ._selection import _SelectionRule
from ._sources import _IndexedView


@inline(.always)
def _count_matches[w: SIMDLength, V: _IndexedView, R: _SelectionRule](
    view: V, rule: R
) -> Int:
    """Count unit contributions without evaluating the projection."""
    comptime assert V.Element == Scalar[R.Input]
    var n = len(view)
    var first = 0
    var total = _CountAccepted.start()
    comptime if w > 1:
        # No intermediate sum can exceed the input length. Keep independent
        # lane counts until the last complete pack, then reduce only once.
        var lanes = SIMD[DType.int64, w]()
        first = n - n % w
        for i in range(0, first, w):
            var x = _load[w, V, R.Input](view, i)
            lanes += _contribution[True](rule, x, rule.matches(x))
        total = Int(lanes.reduce_add())
    # The scalar traversal is also the tail. Never test padding.
    for i in range(first, n):
        var value = _load_one[V, R.Input](view, i)
        total = _CountAccepted.combine(total, Bool(rule.matches(value)))
    return total
