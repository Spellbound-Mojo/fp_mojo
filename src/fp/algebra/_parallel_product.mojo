"""Component-wise admission of ordered regrouping for native products."""

from ._parallel import ParallelMonoid
from .monoids import ProductMonoid


struct _ParallelProduct[L: ParallelMonoid, R: ParallelMonoid](ParallelMonoid):
    """Both witnesses must hold for their components on the same input domain."""
    comptime Algebra = ProductMonoid[Self.L.Algebra, Self.R.Algebra]
