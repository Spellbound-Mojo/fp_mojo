# error: is not a constructor
from fp.data import Ior, Both
def view(values: List[Int]) -> type_of(Span(values)): return Span(values)
def escape(anchor: List[Int]) -> Ior[String, type_of(Span(anchor))]:
    var local = List[Int]([1, 2])
    return Ior[String, type_of(Span(local))](Both(String("warning"), view(local)))
def main():
    var anchor = List[Int]([3])
    _ = escape(anchor)
