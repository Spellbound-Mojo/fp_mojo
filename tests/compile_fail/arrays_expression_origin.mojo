# error: origin_of(local["element"])
from fp.arrays import indexed
from fp.functions import as_binary


def add(var x: Int16, var y: Int16) -> Int16:
    return x + y


def keep(var x: Int16) -> Bool:
    return x > 0


def project(var x: Int16) -> Int16:
    return x


def check(anchor: List[Int16]) raises:
    var local: List[Int16] = [1]
    var outside = indexed(anchor).zip_with(
        indexed(anchor), as_binary(add)
    ).filter[keep]().map[project]()
    var inside = indexed(anchor).zip_with(
        indexed(local), as_binary(add)
    ).filter[keep]().map[project]()
    outside = inside^
    _ = outside.count()


def main() raises:
    check([1])
