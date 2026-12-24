# error: lazy runs require a non-raising semigroup
from fp.algebra import Semigroup
from fp.iteration import collect_list
from fp.iteration._segments import _reduce_runs


struct Raising(Semigroup):
    comptime Value = Int
    comptime Error = Int
    @staticmethod
    def combine(var left: Int, var right: Int) raises Int -> Int:
        raise right


def main():
    var input: List[Tuple[Int, Int]] = [(0, 1), (0, 2)]
    _ = collect_list(_reduce_runs[Int, Raising](input^))
