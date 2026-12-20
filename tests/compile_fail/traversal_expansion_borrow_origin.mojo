# error: constraint
from fp.functions import pipeline
from fp.algebra import OptionalFamily, ListFamily
def mismatch(left: List[Int], right: List[Int]):
    var xs = List[type_of(Span(left))]()
    xs.append(Span(left))
    def wrong(value: type_of(Span(right))) -> Optional[Bool]: return Optional(True)
    _ = pipeline(xs^).filter_effect[OptionalFamily](wrong)
def main(): mismatch([1], [2])
