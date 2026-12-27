"""Choose a traversal for an already eligible pack width."""

from std.sys import simd_width_of
from std.sys.info import size_of


@inline(.always)
def _use_packs[dtype: DType, w: SIMDLength, result: DType = dtype](n: Int) -> Bool:
    """Estimate the cost of an eligible pack, including projected results."""
    comptime if w == 1:
        return False
    elif (
        simd_width_of[dtype]() * size_of[Scalar[dtype]]() != 32
        or w > 2 * simd_width_of[result]()
    ):
        # Use a conservative threshold for other vector sizes and for
        # results spanning more than two registers after widening.
        return n >= 1024
    else:
        # On 32-byte targets the last, partial pack costs more than a
        # complete pack. Preserve the measured short-input crossover.
        return n >= 256 or (n >= 128 and n % w == 0)
