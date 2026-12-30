# error: origin_of(local["element"])
from fp.arrays import indexed


def check(anchor: List[Int32]):
    var local: List[Int32] = [0]
    var item = indexed(Span(anchor))
    item = indexed(Span(local))
    _ = len(item)


def main():
    check([1])
