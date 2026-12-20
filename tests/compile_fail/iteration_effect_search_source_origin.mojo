# error: constraint
from fp.iteration import find_effect
from fp.algebra import OptionalFamily
def mismatch(left:List[Int],right:List[Int]):
    var xs=List[type_of(Span(left))]()
    xs.append(Span(left))
    def wrong(value:type_of(Span(right)))->Optional[Bool]:return Optional(True)
    _=find_effect[OptionalFamily](xs^,wrong)
def main():mismatch([1],[2])
