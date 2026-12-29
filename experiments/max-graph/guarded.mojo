"""An example guarded operation shared by all four clients."""

from fp.callables import Unary
from fp.functions import Composition, flow
from fp.arrays._math import _Guarded as Guarded, _guarded_divide as operation
from fp.iteration._lane_views import _AtWidth


def stage[dtype: DType](numerator: Scalar[dtype]) -> _AtWidth[Guarded[dtype], 1]:
    return _AtWidth[Guarded[dtype], 1](operation(numerator))


@fieldwise_init
struct Widen[dtype: DType, result: DType](Unary):
    comptime Arg = Scalar[Self.dtype]
    comptime Out = Scalar[Self.result]
    var offset: Self.Out

    def call(self, var arg: Self.Arg) -> Self.Out:
        return arg.cast[Self.result]() + self.offset


comptime Chain[dtype: DType, result: DType] = Composition[
    False, 1, _AtWidth[Guarded[dtype], 1], Widen[dtype, result]
]


def chain[dtype: DType, result: DType](args: SIMD[dtype, 2]) -> Chain[dtype, result]:
    # Both operands vary between launches. Construct all stages where they run.
    return flow(stage(args[0]), Widen[dtype, result](args[1].cast[result]()))
