# error: origin_of(local["element"])
from fp.arrays import source


def check(anchor: List[Int32]):
    var local: List[Int32] = [0]
    var item = source(Span(anchor))
    item = source(Span(local))
    _ = len(item)


def main():
    check([1])
