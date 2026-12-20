# error: identical(origin_of(owner["element"]), origin_of(local["element"])) and identical(origin_of(owner["element"]), origin_of(local["element"]))
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.data import ok
from fp.functions import pipeline

def wrong(owner: List[Int]) -> type_of(Span(owner)):
    var local: List[Int] = [1, 2]
    var view = Span(local)
    comptime View = type_of(view)
    def keep(var value: View) -> View: return value
    return pipeline(ok[View](view)).fold_owned(keep, keep)
def main(): _ = wrong([1])
