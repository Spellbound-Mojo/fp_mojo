# error: @10 invalid call to '_select': violated constraint
# error: identical(V.Element, Scalar[R.Input])
from fp.iteration._selection import _Keep, _Less, _Rule
from fp.iteration._sources import _SpanView
from fp.iteration._selection_views import _select


def main():
    var data: List[Int32] = [1]
    _ = _select(_SpanView(data), _Rule(_Less(UInt32(3)), _Keep[.uint32]()))
