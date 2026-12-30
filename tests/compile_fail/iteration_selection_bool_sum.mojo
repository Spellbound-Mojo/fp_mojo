# error: exact selection addition requires 8-, 16- or 32-bit integer outputs
from fp.iteration._masked import _packed
from fp.iteration._lanes import Above
from fp.iteration._selection import _Rule
from fp.iteration._selection_views import _select
from fp.iteration._sources import _SpanView


def main() raises:
    var values: List[Int32] = [0, 1]
    var rule = _Rule(Above(Int32(0)), Above(Int32(0)))
    var query = _packed[4](_select(_SpanView(Span(values)), rule^))
    _ = query.total()
