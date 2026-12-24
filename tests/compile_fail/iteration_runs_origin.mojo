# error: origin_of(local)
from fp.algebra._accumulation import _KeyedExtremum
from fp.iteration._segments import _reduce_runs


def check(anchor: Int):
    var local = 1
    var outer = Pointer(to=anchor)
    var inner = Pointer(to=local)
    comptime Outside = _KeyedExtremum[type_of(outer), Int, True]
    comptime Inside = _KeyedExtremum[type_of(inner), Int, True]
    var a: List[Tuple[Int, Outside.Value]] = [(0, (outer, 1))]
    var b: List[Tuple[Int, Inside.Value]] = [(0, (inner, 2))]
    var expected = _reduce_runs[Int, Outside](a^)
    var actual = _reduce_runs[Int, Inside](b^)
    expected = actual^
    _ = expected^


def main():
    check(0)
