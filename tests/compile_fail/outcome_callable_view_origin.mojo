# error: cannot implicitly convert
# error: origin_of(other["element"])
from fp.functions import pipeline, kleisli
from fp.algebra import IdentityFamily
from fp.data import Result, Err

def wrong(owner: List[Int], other: List[Int]) -> Result[Int, type_of(Span(other))]:
    var view = Span(owner)
    comptime View = type_of(view)
    def error_view(var reason: String) {view} -> View: return view
    var handler = kleisli[IdentityFamily](error_view)
    return pipeline(Result[Int, String](Err(String("bad")))).map_err(handler).get()

def main():
    _ = wrong(List[Int]([1]), List[Int]([2]))
