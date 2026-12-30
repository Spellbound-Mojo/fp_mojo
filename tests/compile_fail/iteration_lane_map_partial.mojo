# error: @18 no matching function in initialization
# error: F.Total
from fp.iteration._lanes import _LaneOp
from support.lanes import _AtWidth
from fp.iteration._views import _Stride, _map_independent


@fieldwise_init
struct Partial(_LaneOp):
    comptime Input = DType.int
    comptime Output = Self.Input

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x


def main():
    _ = _map_independent(_Stride(1, 4, 1), _AtWidth(Partial()))
