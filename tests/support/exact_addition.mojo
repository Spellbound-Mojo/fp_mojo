"""Check the widening contract used by the experimental Int64 reference clients."""

from std.sys.info import size_of
from fp.iteration._properties import _NarrowInteger


struct _ExactAddition[dtype: DType]:
    """Widen admitted projected values before any intermediate addition."""
    @staticmethod
    def check_length(n: Int64) raises:
        comptime assert _NarrowInteger[Self.dtype], (
            "exact selection addition requires 8-, 16- or 32-bit integer outputs"
        )
        # The projection's full range bounds every subset and partial sum.
        # 2**32 * Int32.min and 2**31 * UInt32.max both fit in Int64.
        comptime magnitude_bits = 8 * size_of[Scalar[Self.dtype]]() - Int(Self.dtype.is_signed())
        comptime limit = Int64(1) << Int64(min(32, 63 - magnitude_bits))
        if n > limit:
            raise Error("too many inputs for exact masked addition")
