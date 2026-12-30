# error: masked width must be in 1 through 16
from fp.iteration._sources import _SpanView
from fp.iteration._masked import _packed
from fp.iteration._lanes import _Less
from fp.iteration._selection import _matching
from fp.iteration._selection_views import _select


def main() raises:
    var items: List[Int32] = [0]
    _ = _packed[32](_select(_SpanView(Span(items)), _matching(_Less(Int32(1)))))
