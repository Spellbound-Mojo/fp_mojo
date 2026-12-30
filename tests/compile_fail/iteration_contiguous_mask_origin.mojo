# error: origin_of(local)
from std.collections import Array
from fp.iteration._sources import _SpanCursor
from fp.iteration._masked import _packed
from fp.iteration._lanes import _Less
from fp.iteration._selection import _matching
from fp.iteration._selection_views import _select
from fp.iteration._views import _remaining_view


def check(anchor: Array[Int32, 3]) raises:
    var local: Array[Int32, 3] = [1, 2, 3]
    var rule = _matching(_Less(Int32(5)))
    var outside = _remaining_view(_SpanCursor(anchor)._drop(1))
    var inside = _remaining_view(_SpanCursor(local)._slice(0, 2))
    var outer = _packed[4](_select(outside^, rule.copy()))
    var inner = _packed[4](_select(inside^, rule^))
    outer = inner^
    _ = outer.find()


def main() raises:
    var data: Array[Int32, 3] = [4, 5, 6]
    check(data)
