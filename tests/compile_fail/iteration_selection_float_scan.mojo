# error: exact selection addition requires 8-, 16- or 32-bit integer outputs
from fp.iteration._masked import _scalar
from fp.iteration._lanes import AtLeast, _LaneOp
from fp.iteration._selection import _Rule
from fp.iteration._selection_views import _select
from fp.iteration._sources import _SpanView


@fieldwise_init
struct FloatProjection(_LaneOp):
    comptime Input = DType.int32
    comptime Output = DType.float32
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.cast[Self.Output]()


def main() raises:
    var values: List[Int32] = [1]
    var output = List[Int64](length=1, fill=0)
    var rule = _Rule(AtLeast(Int32(0)), FloatProjection())
    var query = _scalar(_select(_SpanView(Span(values)), rule^))
    _ = query.scan(output)
