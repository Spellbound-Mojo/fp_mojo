# error: @18 no matching function in initialization
# error: F.Total
from fp.iteration._lanes import _LaneOp
from fp.iteration._lane_views import _AtWidth


@fieldwise_init
struct Reciprocal(_LaneOp):
    comptime Input = DType.uint32
    comptime Output = Self.Input

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return SIMD[Self.Output, w](12) // x


def main():
    # Fixing a width cannot make a guarded projection safe on its own.
    _ = _AtWidth[Reciprocal, 4](Reciprocal())
