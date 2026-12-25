# error: @17 invalid call to '_map_lanes': violated constraint
# error: F.Total
from fp.iteration._selection import _LaneOp
from fp.iteration._views import _Stride, _map_lanes


@fieldwise_init
struct Partial(_LaneOp):
    comptime Input = DType.int
    comptime Output = Self.Input

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x


def main():
    _ = _map_lanes(_Stride(1, 4, 1), Partial())
