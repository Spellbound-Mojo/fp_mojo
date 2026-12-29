# error: origin_of(local["element"])
from fp.arrays import indexed, slot


def check(anchor: List[Int16]) raises:
    var local: List[Int16] = [1]
    var plan = slot[1]().slice(0, 1)
    var outside = plan.bind(indexed(Span(anchor)), indexed(Span(anchor)))
    var inside = plan.bind(indexed(Span(anchor)), indexed(Span(local)))
    outside = inside^
    _ = len(outside)


def main() raises:
    check([1])
