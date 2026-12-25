# error: origin_of(local)
from std.collections import Array
from fp.iteration._sources import _SpanView
from fp.iteration._views import _remaining_view


def check(anchor: Array[Float64, 3]) raises:
    var local: Array[Float64, 3] = [1, 2, 3]
    var outer = _SpanView(anchor)
    var cursor = _SpanView(local)._cursor()
    outer = _remaining_view(cursor^._drop(1))
    _ = outer[0]


def main() raises:
    var data: Array[Float64, 3] = [4, 5, 6]
    check(data)
