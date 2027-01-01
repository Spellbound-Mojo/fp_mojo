from std.testing import assert_equal
from fp.algebra import SIMDSumMonoid
from fp.arrays import ParallelMonoid, indexed, stage


struct Sum(ParallelMonoid):
    # Every contiguous sum of these small inputs fits in Int32.
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def advance(var carry: Int32, var item: Int32) -> Tuple[Int32, Int16]:
    return (carry + item, Int16(carry))


def square(var x: Int32) -> Int32:
    return x * x


def main() raises:
    var xs: List[Int32] = [1, 2, 3, 4]
    print(indexed().reduce[Sum]().run(xs))
    var maybe = indexed().reduce_optional[Sum]()
    assert_equal(maybe.run(xs), Optional(Int32(10)))
    var suffix = indexed().prefix[Sum, reverse=True, exclusive=True](rows=2)
    var (totals, remaining) = suffix.run(xs)
    print(totals[0], remaining[0], remaining[1])
    var seeds: List[Int32] = [10, 20]
    var job = indexed().scan[advance](rows=2)
    var (finals, before) = job.run(seeds, xs)
    print(finals[1], before[2], before[3])

    var fold_map_static = indexed().fold_map[Sum, square]()
    assert_equal(fold_map_static.run(xs), Int32(30))

    var fold_map_stage = indexed().fold_map[Sum](stage[square]())
    assert_equal(fold_map_stage.run(xs), Int32(30))
