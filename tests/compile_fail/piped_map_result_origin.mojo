# error: cannot implicitly convert
from fp.functions import pipeline

def mismatch(anchor: List[Int], local: List[Int]) raises:
    def outer(value: Int) {ref anchor} -> type_of(Span(anchor)):
        return Span(anchor)
    var xs: List[Int] = [1]
    var expected = pipeline(xs^).map(outer).get()
    def inner(value: Int) {ref local} -> type_of(Span(local)):
        return Span(local)
    var ys: List[Int] = [1]
    expected = pipeline(ys^).map(inner).get()
    _ = expected^

def main() raises:
    mismatch([10, 20], [30, 40])
