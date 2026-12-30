# error: @16 invalid call to '_packed'
from support.selection import _packed
from fp.iteration._lanes import _Keep
from support.lanes import _Less
from fp.iteration._selection import _Rule
from fp.iteration._selection_views import _select
from fp.iteration._sources import _SpanView
from support.views import _reverse


def main() raises:
    var data: List[Int32] = [1, 2, 3]
    var rule = _Rule(_Less(Int32(3)), _Keep[.int32]())
    var positions = _select(_reverse(_SpanView(data)), rule^)
    _ = positions[0]
    _ = _packed[4](positions^)
