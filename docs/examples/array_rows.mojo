from fp.algebra import SIMDSumMonoid
from fp.arrays import Executor, ParallelMonoid, slot


struct Sum(ParallelMonoid):
    # Every contiguous sum of these small inputs fits in Int32.
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def advance(var carry: Int32, var item: Int32) -> Tuple[Int32, Int16]:
    return (carry + item, Int16(carry))


def main() raises:
    var ex = Executor()
    var xs: List[Int32] = [1, 2, 3, 4]
    print(ex.run(slot().reduce[Sum](), xs))
    var suffix = slot().prefix[Sum, reverse=True, exclusive=True](rows=2)
    var (totals, remaining) = ex.run(suffix, xs)
    print(totals[0], remaining[0], remaining[1])
    var seeds: List[Int32] = [10, 20]
    var job = slot().scan[advance](rows=2)
    var (finals, before) = ex.run(job, seeds, xs)
    print(finals[1], before[2], before[3])
