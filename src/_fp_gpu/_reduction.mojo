"""Lossless representations and permissions for parallel algebras."""

from std.collections import Array
from std.builtin.rebind import rebind_var
from fp.algebra._parallel import _ParallelMonoid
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
    C.Size == 1 and C.Word.is_integral() and C.Encoding == _ScalarWords[C.Word]
    and C.Execution.Algebra == SIMDSumMonoid[C.Word, 1]
)


# Unlike adjacent regrouping, butterfly and row reductions can combine
# nonadjacent positions. Their admission requires every subset to fit.
comptime _PermutableAddition[C: _ReductionCodec] = (
    _ScalarAddition[C] and C.Execution == _ExactSum[C.Word]
)


@inline(.always)
def _combine_words[C: _ReductionCodec](
    left: C.Words, right: C.Words,
) raises C.Execution.Algebra.Error -> C.Words:
    """Combine two adjacent summaries in input order."""
    return C.encode(C.Execution.Algebra.combine(C.decode(left), C.decode(right)))
