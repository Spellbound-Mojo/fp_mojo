"""An example guarded operation shared by all four clients."""

from fp.iteration._lanes import _LaneOp, _Greater
from fp.iteration._selection import _MaskedProjection, _Rule
from fp.iteration._lane_views import _AtWidth


@fieldwise_init
struct Divide[dtype: DType](_LaneOp):
    comptime Input = Self.dtype
    comptime Output = Self.dtype
    var numerator: Scalar[Self.dtype]

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return SIMD[Self.Output, w](self.numerator) // x


comptime Guarded[dtype: DType] = _MaskedProjection[_Rule[_Greater[dtype], Divide[dtype]]]


def operation[dtype: DType](numerator: Scalar[dtype]) -> Guarded[dtype]:
    return _MaskedProjection(_Rule(_Greater(Scalar[dtype](0)), Divide(numerator)))


def stage[dtype: DType](numerator: Scalar[dtype]) -> _AtWidth[Guarded[dtype], 1]:
    return _AtWidth[Guarded[dtype], 1](operation(numerator))
