"""Product and segment witnesses for the parallel reduction clients."""

from fp.algebra._parallel import ParallelMonoid
from fp.algebra.protocols import Monoid
from fp.algebra.monoids import ProductMonoid


struct _Segmented[M: Monoid](Monoid):
    """A summary remembers whether its interval contains any head.

    The payload describes the suffix starting at the last such head, or
    the entire interval when there is none. A head on the right makes the
    entire left payload irrelevant, even when it lies several groups away.
    """
    comptime Value = Tuple[Bool, Self.M.Value]
    comptime Error = Self.M.Error

    @staticmethod
    def empty() raises Self.Error -> Self.Value:
        return (False, Self.M.empty())

    @staticmethod
    def combine(var left: Self.Value, var right: Self.Value) raises Self.Error -> Self.Value:
        if right[0]:
            return right^
        var (seen, a) = left^
        var (other, b) = right^
        _ = other
        return (seen, Self.M.combine(a^, b^))


struct _ParallelSegments[P: ParallelMonoid](ParallelMonoid):
    """Regroup only when all ordered subintervals have admitted summaries."""
    comptime Algebra = _Segmented[Self.P.Algebra]


struct _ParallelProduct[L: ParallelMonoid, R: ParallelMonoid](ParallelMonoid):
    """Both witnesses must hold for their components on the same input domain."""
    comptime Algebra = ProductMonoid[Self.L.Algebra, Self.R.Algebra]
