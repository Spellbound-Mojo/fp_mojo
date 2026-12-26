"""Native-word transport and ordered lane reduction, independent of sources."""

from max.gpu import lane_id, WARP_SIZE
from max.gpu.primitives import warp
from std.collections import Array
from std.sys.info import is_gpu
from fp.algebra._parallel import _ParallelMonoid, _check_parallel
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
    comptime for level in range(5):
        comptime step = 1 << level
        var later = words.copy()
        comptime for k in range(C.Size):
            later[k] = warp.shuffle_down(words[k], UInt32(step))
        if lane_id() % (2 * step) == 0:
            words = C.encode(C.Execution.Algebra.combine(C.decode(words), C.decode(later)))
    return words^
