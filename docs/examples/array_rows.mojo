from fp.algebra import SIMDSumMonoid
from fp.arrays import Executor, ParallelMonoid, Prefix, Reduction, scan, slot


struct Sum(ParallelMonoid):
    # Every contiguous sum of these small inputs fits in Int32.
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def advance(var carry: Int32, var item: Int32) -> Tuple[Int32, Int16]:
    return (carry + item, Int16(carry))


def main() raises:
    var ex = Executor()
    var xs: List[Int32] = [1, 2, 3, 4]
    var job = slot()
    print(ex.run(job, Reduction[Sum](), xs))
    var (totals, remaining) = ex.run(job, Prefix[Sum, reverse=True, exclusive=True](2), xs)
    print(totals[0], remaining[0], remaining[1])
    var seeds: List[Int32] = [10, 20]
    var (finals, before) = ex.run(job, scan[advance](2), seeds, xs)
    print(finals[1], before[2], before[3])
