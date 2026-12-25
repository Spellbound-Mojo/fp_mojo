# error: origin_of(local)
from std.collections import Array
from fp.iteration._contiguous import _SpanCursor


def check(anchor: Array[Int32, 3]) raises:
    var local: Array[Int32, 3] = [1, 2, 3]
    var outer = _SpanCursor(anchor)._drop(1)
    var inner = _SpanCursor(local)._slice(0, 2)._take(1)
    outer = inner^
    _ = outer^


def main() raises:
    var data: Array[Int32, 3] = [4, 5, 6]
    check(data)
