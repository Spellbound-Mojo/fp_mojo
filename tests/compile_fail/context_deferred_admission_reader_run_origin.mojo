# error: @22 invalid call to 'run': lacking evidence to prove correctness
# error: constraint declared here needs evidence
# error: origin_of(left["element"])
# error: origin_of(right["element"])
from fp.effects import ReaderT, ReaderAction, run
from fp.algebra import ResultFamily
from fp.data import Result, Err

@fieldwise_init
struct Wrong[expected: ImmOrigin, actual: ImmOrigin](ReaderAction):
    var error: Span[Int, Self.actual]
    comptime Family = ReaderT[ResultFamily[Span[Int, Self.expected]], Int]
    comptime Env = Int
    comptime Value = Int
    comptime Out[o: ImmOrigin] = Result[Int, Span[Int, Self.actual]]
    def run[o: ImmOrigin](deinit self, ref[o] env: Int) -> Self.Out[o]:
        return Err(self.error)

def check(left: List[Int], right: List[Int]):
    comptime I = ReaderT[ResultFamily[type_of(Span(left))], Int]
    var wrong = Wrong[type_of(Span(left)).origin, type_of(Span(right)).origin](Span(right))
    _ = run[I](wrong^, 0)

def main():
    var left = List[Int]([1])
    var right = List[Int]([2])
    check(left, right)
