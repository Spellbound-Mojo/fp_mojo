# error: @12 invalid call to '_select': violated constraint
# error: identical(V.Element, Scalar[R.Input])
from fp.iteration._lanes import _Keep
from support.lanes import _Less
from fp.iteration._selection import _Rule
from fp.iteration._selection_views import _select
from fp.iteration._sources import _SpanView


def main():
    var data: List[Int32] = [1]
    _ = _select(_SpanView(data), _Rule(_Less(UInt32(3)), _Keep[.uint32]()))
