# error: parallel row folds need the matching monoid consumer
from fp.algebra import ProductMonoid, SIMDSumMonoid, Monoid
from fp.arrays import ParallelMonoid, indexed
from fp.iteration import sum


struct Multiply(Monoid):
    comptime Value = Int32

    @staticmethod
    def empty() -> Int32:
        return 1

    @staticmethod
    def combine(var a: Int32, var b: Int32) -> Int32:
        return a * b


struct Wrong(ParallelMonoid):
    comptime Algebra = ProductMonoid[SIMDSumMonoid[.int32, 1], Multiply]


def two() -> type_of(sum[.int32, 1]() & sum[.int32, 1]()):
    return sum[.int32, 1]() & sum[.int32, 1]()


def main() raises:
    _ = indexed().fold_rows[two, parallel=Wrong](1)
