# error: exact selection addition requires 8-, 16- or 32-bit integer outputs
from fp.iteration._cpu_selection import _cpu
from fp.iteration._lanes import AtLeast, _LaneOp
from fp.iteration._selection import _Rule
from fp.iteration._selection_views import _select
from fp.iteration._sources import _SpanView


@fieldwise_init
struct WideProjection(_LaneOp):
    comptime Input = DType.int32
    comptime Output = DType.int64
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.cast[Self.Output]()


def main() raises:
    var values: List[Int32] = [1]
    var rule = _Rule(AtLeast(Int32(0)), WideProjection())
    var query = _cpu(_select(_SpanView(Span(values)), rule^))
    _ = query.total()
