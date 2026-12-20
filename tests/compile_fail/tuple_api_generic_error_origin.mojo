# error: cannot implicitly convert
from fp.data import Result, Ok, Err
from fp.algebra import ResultFamily
from algebra_support.tuple_contracts import attached_left, attached_right

def wrong(mut owner: List[Int]) -> Result[Tuple[Int, Int], type_of(Span(owner))]:
    var local: List[Int] = [1]
    return attached_right[ResultFamily[type_of(Span(local))]](Result[Int, type_of(Span(local))](Err(Span(local))), 7)

def main():
    var owner: List[Int] = [2]
    _ = wrong(owner)
