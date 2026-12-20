# error: origin_of(local["element"])
from fp.iteration import find_map_effect
from fp.algebra import OptionalFamily
def mismatch(anchor:List[Int], local:List[Int]):
    comptime View=type_of(Span(local))
    def wrong(var value:Int) {ref local} ->Optional[Optional[View]]:return Optional(Optional(Span(local)))
    var escaped:Optional[Optional[type_of(Span(anchor))]]=find_map_effect[OptionalFamily](range(3),wrong)
    _=escaped^
def main():mismatch([1], [2])
