"""MAX collectives selected by independently established algebraic laws."""

from max.gpu import lane_id, WARP_SIZE
from max.gpu.primitives import warp
from std.sys.info import is_gpu
from fp.algebra._parallel import _check_parallel
from ._reduction import _ReductionCodec, _ScalarAddition, _PermutableAddition, _combine_words


@inline(.always)
def _ordered_reduce[C: _ReductionCodec](var words: C.Words
) raises C.Execution.Algebra.Error -> C.Words:
    """Reduce one full 32-lane group; only lane zero holds the final result.

    Every lane must participate, with identity padding for absent inputs.
    Increasing distances merge adjacent segments left first. Unlike a
    butterfly or decreasing-distance tree this preserves noncommutative
    combinations, including first-key extrema on ties.
    """
    comptime assert is_gpu() and WARP_SIZE == 32
    comptime assert C.Size > 0
    _check_parallel[C.Execution]()
    comptime if _PermutableAddition[C]:
        words[0] = warp.sum(words[0])
    elif _ScalarAddition[C]:
        # The public law permits adjacent groupings only. The final prefix
        # covers the full group without combining distant lanes first.
        words[0] = warp.shuffle_idx(warp.prefix_sum(words[0]), UInt32(WARP_SIZE - 1))
    else:
        # Keep one copy of the potentially nested algebra in the unoptimized
        # kernel. The five adjacent merges and their operand order are unchanged.
        for level in range(5):
            var step = 1 << level
            var later = words.copy()
            comptime for k in range(C.Size):
                later[k] = warp.shuffle_down(words[k], UInt32(step))
            if lane_id() % (2 * step) == 0:
                words = _combine_words[C](words, later)
    return words^
