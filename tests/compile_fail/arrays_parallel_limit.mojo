# error: parallel row folds need the matching monoid consumer
from fp.algebra import SIMDSumMonoid
from fp.arrays import ParallelMonoid, indexed
from fp.iteration import sum


struct Add(ParallelMonoid):
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def same(var x: Int32) -> Int32:
    return x


def make() -> type_of(sum[.int32, 1]().take(2).map(same)):
    return sum[.int32, 1]().take(2).map(same)


def main() raises:
    _ = indexed().fold_rows[make, parallel=Add](2)
