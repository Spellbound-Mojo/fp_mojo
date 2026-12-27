"""Choose a traversal for an already eligible pack width."""

from std.sys import simd_width_of
from std.sys.info import size_of


@inline(.always)
def _use_packs[dtype: DType, w: SIMDLength](n: Int) -> Bool:
    """A partial pack needs more preceding work to pay for the tail."""
    comptime if w == 1:
        return False
    elif simd_width_of[dtype]() * size_of[Scalar[dtype]]() != 32:
        # The short-input thresholds were measured on 32-byte vectors.
        return n >= 1024
    else:
        return n >= 256 or (n >= 128 and n % w == 0)
