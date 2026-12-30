# error: exact selection addition requires 8-, 16- or 32-bit integer outputs
from fp.iteration._lanes import _Keep
from support.lanes import _Less
from fp.iteration._selection import _Rule
from fp.iteration._selection_views import _select
from support.selection import _scalar
from fp.iteration._sources import _SpanView


def main() raises:
    var values: List[Float32] = [1]
    var rule = _Rule(_Less(Float32(3.0)), _Keep[.float32]())
    var query = _scalar(_select(_SpanView(Span(values)), rule^))
    _ = query.total()
