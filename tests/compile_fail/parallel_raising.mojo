# error: parallel reduction requires non-raising algebra
from fp.algebra import Monoid
from fp.algebra._parallel import _ParallelMonoid, _check_parallel


struct Raising(Monoid):
    comptime Value = Int
    comptime Error = Int

    @staticmethod
    def empty() -> Int:
        return 0

    @staticmethod
    def combine(var left: Int, var right: Int) raises Int -> Int:
        if right < 0:
            raise right
        return left + right


struct Rejected(_ParallelMonoid):
    comptime Algebra = Raising


def main():
    _check_parallel[Rejected]()
