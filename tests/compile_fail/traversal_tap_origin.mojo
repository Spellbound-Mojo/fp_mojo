# error: constraint
from fp.functions import pipeline
from fp.algebra import OptionalFamily
def mismatch(left: List[Int], right: List[Int]):
    var values = List[type_of(Span(left))]()
    values.append(Span(left))
    def project(view: type_of(Span(right))) -> Optional[Int]: return Optional(len(view))
    _ = pipeline(values^).traverse_tap[OptionalFamily](project)
def main(): mismatch([1], [2])
