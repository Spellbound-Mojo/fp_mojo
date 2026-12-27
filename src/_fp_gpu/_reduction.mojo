"""Bind independent value representations to ordered parallel algebras."""

from max.gpu import lane_id, WARP_SIZE
from max.gpu.primitives import warp
from std.sys.info import is_gpu
from std.collections import Array
from std.builtin.rebind import rebind_var
from fp.algebra._parallel import _ParallelMonoid, _check_parallel
from fp.algebra._parallel_product import _ParallelProduct
from fp.algebra._segmented import _ParallelSegments
from fp.algebra.monoids import SIMDSumMonoid
from ._value_codec import _ValueCodec, _ScalarWords, _BooleanWords, _ProductWords


trait _ReductionCodec:
    """Bind a lossless representation to an explicitly admitted parallel algebra."""
    comptime Execution: _ParallelMonoid
    comptime Encoding: _ValueCodec
    comptime Word = Self.Encoding.Word
    comptime Size = Self.Encoding.Size
    comptime Words = Array[Scalar[Self.Word], Self.Size]

    # Native Array signatures require restating exact associated-type equality.
    @staticmethod
    def encode(var value: Self.Execution.Algebra.Value) -> Self.Words:
        comptime assert Self.Execution.Algebra.Value == Self.Encoding.Value, "encoding and algebra must have the same value type"
        return rebind_var[Self.Words](Self.Encoding.encode(rebind_var[Self.Encoding.Value](value^)))

    @staticmethod
    def decode(words: Self.Words) -> Self.Execution.Algebra.Value:
        comptime assert Self.Execution.Algebra.Value == Self.Encoding.Value, "encoding and algebra must have the same value type"
        return rebind_var[Self.Execution.Algebra.Value](Self.Encoding.decode(rebind[Array[Scalar[Self.Encoding.Word], Self.Encoding.Size]](words)))


struct _Encoded[P: _ParallelMonoid, C: _ValueCodec](_ReductionCodec):
    comptime Execution = Self.P
    comptime Encoding = Self.C


comptime _ScalarCodec[P: _ParallelMonoid, dtype: DType] = _Encoded[P, _ScalarWords[dtype]]
comptime _BooleanCodec[P: _ParallelMonoid, dtype: DType] = _Encoded[P, _BooleanWords[dtype]]
struct _ProductCodec[
    L: _ReductionCodec, R: _ReductionCodec,
    P: _ParallelMonoid = _ParallelProduct[L.Execution, R.Execution],
](_ReductionCodec) where L.Encoding.Word == R.Encoding.Word:
    comptime Execution = Self.P
    comptime Encoding = _ProductWords[Self.L.Encoding, Self.R.Encoding]


comptime _SegmentCodec[C: _ReductionCodec] = _Encoded[
    _ParallelSegments[C.Execution], _ProductWords[_BooleanWords[C.Encoding.Word], C.Encoding]
]


struct _ExactSum[dtype: DType](_ParallelMonoid):
    """The caller bounds every subset sum, including nonadjacent lanes."""
    comptime Algebra = SIMDSumMonoid[Self.dtype, 1]


comptime _SumCodec = _ScalarCodec[_ExactSum[.int64], .int64]


# Direct scalar storage and an integer addition law permit MAX's inclusive
# adjacent scan. Its butterfly reduction needs the stronger subset proof.
comptime _ScalarAddition[C: _ReductionCodec] = (
    C.Word.is_integral() and C.Encoding == _ScalarWords[C.Word]
    and C.Execution.Algebra == SIMDSumMonoid[C.Word, 1]
)


@inline(.always)
def _combine_words[C: _ReductionCodec](
    left: C.Words, right: C.Words,
) raises C.Execution.Algebra.Error -> C.Words:
    """Combine two adjacent summaries in input order."""
    return C.encode(C.Execution.Algebra.combine(C.decode(left), C.decode(right)))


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
    comptime if _ScalarAddition[C] and C.Execution == _ExactSum[C.Word]:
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
