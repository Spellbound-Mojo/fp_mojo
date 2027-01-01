# error: parallel row folds need the matching monoid consumer
from fp.algebra import SIMDSumMonoid
from fp.arrays import ParallelMonoid, indexed
from fp.iteration import accumulating


struct Add(ParallelMonoid):
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def plus(var acc: Int32, item: Int32) -> Int32:
    return acc + item


def make() -> type_of(accumulating(Int32(0), plus)):
    return accumulating(Int32(0), plus)


def main() raises:
    _ = indexed().fold_rows[make, parallel=Add](2)
