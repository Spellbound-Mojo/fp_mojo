# error: @14 invalid call to '_packed'
from fp.iteration._masked import _packed
from fp.iteration._selection import _Keep, _Less, _Rule
from fp.iteration._sources import _SpanView
from fp.iteration._views import _reverse
from fp.iteration._selection_views import _select


def main() raises:
    var data: List[Int32] = [1, 2, 3]
    var rule = _Rule(_Less(Int32(3)), _Keep[.int32]())
    var positions = _select(_reverse(_SpanView(data)), rule^)
    _ = positions[0]
    _ = _packed[4](positions^)
