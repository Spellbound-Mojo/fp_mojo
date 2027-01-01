# error: parallel row folds need the matching monoid consumer
from fp.algebra import IntProductMonoid
from fp.arrays import ParallelMonoid, indexed
from fp.iteration import sum


struct Multiply(ParallelMonoid):
    comptime Algebra = IntProductMonoid


def make() -> type_of(sum()):
    return sum()


def main() raises:
    _ = indexed().fold_rows[make, parallel=Multiply](2)
