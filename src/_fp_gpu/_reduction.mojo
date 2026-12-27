"""Native-word transport and ordered lane reduction, independent of sources."""

from max.gpu import lane_id, WARP_SIZE
from max.gpu.primitives import warp
from std.collections import Array
from std.sys.info import is_gpu
from fp.algebra._parallel import _ParallelMonoid, _check_parallel
from fp.algebra._parallel_product import _ParallelProduct
from fp.algebra._segmented import _ParallelSegments
from fp.algebra.monoids import BoolAnyMonoid, SIMDSumMonoid
from std.builtin.rebind import rebind_var


trait _ReductionCodec:
    """Lossless device transport for the execution witness's admitted values.

    Encode/decode must be pure, repeatable and non-raising, preserving the
    native value including the identity. Words must be supported by shuffle.
    They cannot encode references to lane-local storage or transfer ownership
    between lanes. This boundary transports values, not resource handles.
    """
    comptime Execution: _ParallelMonoid
    comptime Word: DType
    comptime Size: Int
    comptime Words = Array[Scalar[Self.Word], Self.Size]

    @staticmethod
    def encode(var value: Self.Execution.Algebra.Value) -> Self.Words:
        ...

    @staticmethod
    def decode(words: Self.Words) -> Self.Execution.Algebra.Value:
        ...


struct _ScalarCodec[P: _ParallelMonoid, dtype: DType](_ReductionCodec):
    """Transport a native scalar without conversion or a new algebra."""
    comptime Execution = Self.P
    comptime Word = Self.dtype
    comptime Size = 1

    @staticmethod
    def encode(var value: Self.Execution.Algebra.Value) -> Self.Words:
        comptime assert Self.Execution.Algebra.Value == Scalar[Self.Word]
        return [rebind_var[Scalar[Self.Word]](value^)]

    @staticmethod
    def decode(words: Self.Words) -> Self.Execution.Algebra.Value:
        comptime assert Self.Execution.Algebra.Value == Scalar[Self.Word]
        return rebind_var[Self.Execution.Algebra.Value](words[0])


struct _ExactInt64Sum(_ParallelMonoid):
    """Regroup only after the consumer proves every partial sum fits Int64.

    Each caller supplies its own bound, including for every partial sum.
    The element type alone cannot establish this property.
    """
    comptime Algebra = SIMDSumMonoid[.int64, 1]


comptime _SumCodec = _ScalarCodec[_ExactInt64Sum, .int64]


@inline(.always)
def _copy_words[start: Int, target: Int, size: Int, src: DType, dst: DType, n: Int, m: Int](
    words: Array[Scalar[src], n], mut result: Array[Scalar[dst], m],
):
    # Mojo 1.3 needs native Array parameters to index associated word types.
    comptime assert src == dst
    comptime assert size > 0 and 0 <= start <= n - size and 0 <= target <= m - size
    comptime for i in range(size):
        result[target + i] = rebind[Scalar[dst]](words[start + i])


struct _ProductCodec[
    L: _ReductionCodec, R: _ReductionCodec,
    P: _ParallelMonoid = _ParallelProduct[L.Execution, R.Execution],
](_ReductionCodec) where (
    L.Word == R.Word
):
    """Concatenate two lossless representations without interpreting their fields.

    A device row and each shuffle have a single native word type. Leaf codecs
    choose that representation independently of their algebra's value type.
    """
    # A different algebra can use the exact same physical pair, for example
    # a segmented prefix where the first field controls the second.
    comptime Execution = Self.P
    comptime Pair = Tuple[Self.L.Execution.Algebra.Value, Self.R.Execution.Algebra.Value]
    comptime Word = Self.L.Word
    comptime Size = Self.L.Size + Self.R.Size

    @staticmethod
    def encode(var value: Self.Execution.Algebra.Value) -> Self.Words:
        comptime assert Self.Execution.Algebra.Value == Self.Pair
        var (first, second) = rebind_var[Self.Pair](value^)
        var left = Self.L.encode(first^)
        var right = Self.R.encode(second^)
        var words = Self.Words(fill=0)
        _copy_words[0, 0, Self.L.Size](left, words)
        _copy_words[0, Self.L.Size, Self.R.Size](right, words)
        return words^

    @staticmethod
    def decode(words: Self.Words) -> Self.Execution.Algebra.Value:
        var left = Array[Scalar[Self.L.Word], Self.L.Size](fill=0)
        var right = Array[Scalar[Self.R.Word], Self.R.Size](fill=0)
        _copy_words[0, 0, Self.L.Size](words, left)
        _copy_words[Self.L.Size, 0, Self.R.Size](words, right)
        comptime assert Self.Execution.Algebra.Value == Self.Pair
        return rebind_var[Self.Execution.Algebra.Value]((Self.L.decode(left), Self.R.decode(right)))


struct _BooleanCodec[P: _ParallelMonoid, dtype: DType](_ReductionCodec):
    """Transport a Boolean as zero or one in a partner's native word type."""
    comptime Execution = Self.P
    comptime Word = Self.dtype
    comptime Size = 1

    @staticmethod
    def encode(var value: Self.Execution.Algebra.Value) -> Self.Words:
        comptime assert Self.Execution.Algebra.Value == Bool
        return [Scalar[Self.Word](rebind_var[Bool](value^))]

    @staticmethod
    def decode(words: Self.Words) -> Self.Execution.Algebra.Value:
        comptime assert Self.Execution.Algebra.Value == Bool
        return rebind_var[Self.Execution.Algebra.Value](Bool(words[0]))


struct _HasHead(_ParallelMonoid):
    comptime Algebra = BoolAnyMonoid


comptime _SegmentCodec[C: _ReductionCodec] = _ProductCodec[
    _BooleanCodec[_HasHead, C.Word], C, _ParallelSegments[C.Execution]
]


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
