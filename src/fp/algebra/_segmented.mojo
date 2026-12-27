"""Lift an ordered associative summary to runs separated by head flags."""

from ._parallel import _ParallelMonoid
from .protocols import Monoid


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


struct _ParallelSegments[P: _ParallelMonoid](_ParallelMonoid):
    """Regroup only when all ordered subintervals have admitted summaries."""
    comptime Algebra = _Segmented[Self.P.Algebra]
