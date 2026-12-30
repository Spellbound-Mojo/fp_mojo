# error: selection requires a total Boolean predicate
from fp.iteration._lanes import Above, _LaneOp
from support.lanes import _Then
from support.lanes import _matching


@fieldwise_init
struct Partial(_LaneOp):
    comptime Input = DType.int32
    comptime Output = Self.Input

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return Int32(1) // x


def main():
    _ = _matching(_Then(Partial(), Above(Int32(0))))
