# error: cannot implicitly convert
from fp.data import NonEmptyList

def view(values: List[Int]) -> type_of(Span(values)):
    return Span(values)

def escape(anchor: List[Int]) -> NonEmptyList[type_of(Span(anchor))]:
    var local = List[Int]([1, 2])
    var borrowed = view(local)
    return NonEmptyList(borrowed)

def main():
    var anchor = List[Int]([3])
    _ = escape(anchor)
