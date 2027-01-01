# error: cannot implicitly convert
# error: origin_of(other)
from fp.iteration import iterated
from fp.arrays import stage
from std.iter import iter


def twice(var x: Int) -> Int:
    return 2 * x


def check(anchor: List[Int], other: List[Int]):
    var expected = iterated(iter(anchor)).map(stage[twice]())
    var same: type_of(expected) = iterated(iter(anchor)).map[twice]()
    var invalid: type_of(expected) = iterated(iter(other)).map[twice]()
    _ = expected^
    _ = same^
    _ = invalid^


def main():
    var anchor: List[Int] = [1, 2]
    var other: List[Int] = [3, 4]
    check(anchor, other)
