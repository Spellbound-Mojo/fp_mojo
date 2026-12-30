# error: origin_of(local["element"])
from fp.arrays import indexed


def check(anchor: List[Int16]) raises:
    var local: List[Int16] = [1]
    var plan = indexed[1]().slice(0, 1)
    var outside = plan.bind(indexed(anchor), indexed(anchor))
    var inside = plan.bind(indexed(anchor), indexed(local))
    outside = inside^
    _ = len(outside)


def main() raises:
    check([1])
