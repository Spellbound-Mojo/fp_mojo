# error: origin_of(local)
from std.collections import Array
from fp.iteration._sources import _SpanCursor
from fp.iteration._masked import _below


def check(anchor: Array[Int32, 3]) raises:
    var local: Array[Int32, 3] = [1, 2, 3]
    var outer = _below[4](_SpanCursor(anchor)._drop(1), 5)
    var inner = _below[4](_SpanCursor(local)._slice(0, 2), 5)
    outer = inner^
    _ = outer.find()


def main() raises:
    var data: Array[Int32, 3] = [4, 5, 6]
    check(data)
