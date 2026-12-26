# error: origin_of(local)
from std.collections import Array
from fp.iteration._sources import _array_cursor


def check(mut anchor: Int):
    var local = 2
    var first = Pointer(to=anchor)
    var second = Pointer(to=local)
    var outside: Array[type_of(first), 1] = [first]
    var inside: Array[type_of(second), 1] = [second]
    var expected = _array_cursor(outside^)
    var actual = _array_cursor(inside^)
    expected = actual^
    _ = expected^


def main():
    var anchor = 1
    check(anchor)
