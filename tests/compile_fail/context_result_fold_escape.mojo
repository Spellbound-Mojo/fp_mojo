# error: identical(origin_of(owner), origin_of(local)) and identical(origin_of(owner), origin_of(local))
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.data import ok
from fp.functions import pipeline

def wrong(owner: List[Int]) -> Span[Int, origin_of(owner)]:
    var local: List[Int] = [1, 2]
    var view = Span(local)
    comptime View = type_of(view)
    def keep(var value: View) -> View: return value
    return pipeline(ok[View](view)).fold_owned(keep, keep)
def main(): _ = wrong([1])
