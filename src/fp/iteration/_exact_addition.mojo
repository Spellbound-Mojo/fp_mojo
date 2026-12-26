"""Numerical admission for exact selection sums, independent of traversal."""

from ._properties import _SelectionInteger
from ._selection import _SelectionRule


struct _ExactAddition[dtype: DType]:
    """Widen admitted projected values before any intermediate addition."""
    comptime Accumulator = DType.int64

    @staticmethod
    def check_type():
        comptime assert _SelectionInteger[Scalar[Self.dtype]], (
            "exact selection addition requires 8-, 16- or 32-bit integer outputs"
        )

    @staticmethod
    def check_length(n: Int64) raises:
        Self.check_type()
        # The projection's full range bounds every subset and partial sum.
        # 2**32 * Int32.min and 2**31 * UInt32.max both fit in Int64.
        comptime limit = Int64(1) << 31 if Self.dtype == .uint32 else Int64(1) << 32
        if n > limit:
            raise Error("too many inputs for exact masked addition")

    @staticmethod
    @inline(.always)
    def lift[w: SIMDLength](x: SIMD[Self.dtype, w]) -> SIMD[Self.Accumulator, w]:
        Self.check_type()
        return x.cast[Self.Accumulator]()


@inline(.always)
def _contribution[rank: Bool, R: _SelectionRule, w: SIMDLength](
    rule: R, x: SIMD[R.Input, w], mask: SIMD[DType.bool, w]
) -> SIMD[DType.int64, w]:
    # A selected zero counts as one. Counting never invokes the projection.
    comptime if rank:
        return mask.cast[DType.int64]()
    else:
        return _ExactAddition[R.Output].lift(rule.projected(x, mask))
