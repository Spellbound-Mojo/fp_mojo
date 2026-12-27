# error: selection requires a total Boolean predicate
from fp.iteration._lanes import _Keep, _LaneOp
from fp.iteration._selection import _Rule


@fieldwise_init
struct Partial(_LaneOp):
    comptime Input = DType.int32
    comptime Output = DType.bool

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return (Int32(1) // x).gt(0)


def main():
    _ = _Rule(Partial(), _Keep[.int32]())
