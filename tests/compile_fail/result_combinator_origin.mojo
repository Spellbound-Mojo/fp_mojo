# error: constraint
from fp.data import Result, Ok
def mismatch(left: List[Int], right: List[Int]):
    var value = Result[type_of(Span(left)), String](Ok(Span(left)))
    def project(view: type_of(Span(right))) -> Result[Int, String]: return Ok(len(view))
    _ = value^.flat_tap(project)
def main(): mismatch([1], [2])
