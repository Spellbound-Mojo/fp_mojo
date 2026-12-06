# error: identical(origin_of(owner), origin_of(local)) and identical(origin_of(owner), origin_of(local))
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.functions import pipeline
from fp.effects import Reader, ResultT, run
comptime R = Reader[Int]
def twice(var value: Int) -> Int: return value * 2

def external(owner: List[Int]) -> Span[Int, origin_of(owner)]:
    return run[R](pipeline(R.pure(Span(owner))).get(), 0)
def wrong(owner: List[Int]) -> Span[Int, origin_of(owner)]:
    var local: List[Int] = [1]
    return external(local)
def main():
    var owner: List[Int] = [2]
    _ = wrong(owner)
